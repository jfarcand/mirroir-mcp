/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: Semver-ish version parsing + constraint matching for archetype resolution.
// ABOUTME: Picks the best installed pack version and answers lockfile freshness checks.

use std::fs;
use std::path::Path;

use crate::error::{Result, RunnerError};
use crate::mirroir::error::MirroirError;
use crate::parser::mirroir_plan::Constraint;

/// Which version of an archetype a resolution asks for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VersionRequest<'a> {
    /// The version `mirroir.lock` records: used as is.
    Locked(&'a str),
    /// The reference's `@<version>` constraint, or `None` when it has none.
    Constraint(Option<&'a str>),
}

impl<'a> VersionRequest<'a> {
    /// The lock's version when there is one, else the reference's constraint.
    #[must_use]
    pub fn new(locked: Option<&'a str>, constraint: Option<&'a str>) -> Self {
        locked.map_or(Self::Constraint(constraint), Self::Locked)
    }
}

/// Resolve a concrete version (directory name) for a pack/user-global archetype.
///
/// Precedence: a locked version wins; then an exact `@x.y.z` constraint;
/// otherwise the highest installed directory under `root` that satisfies the
/// constraint.
///
/// # Errors
///
/// * [`MirroirError::ArchetypeNotFound`] when `root` is unreadable or no
///   installed version satisfies the constraint.
/// * [`MirroirError::InvalidArchetypeRef`] for a constraint [`Constraint::parse`]
///   refuses.
pub fn resolve_version_from_constraint(root: &Path, request: VersionRequest<'_>) -> Result<String> {
    let ref_constraint = match request {
        VersionRequest::Locked(version) => return Ok(version.to_owned()),
        VersionRequest::Constraint(constraint) => constraint,
    };
    if let Some(v) = ref_constraint
        && let Some(parsed) = parse_exact_version(v)
    {
        return Ok(format!("{}.{}.{}", parsed.0, parsed.1, parsed.2));
    }
    let entries = read_installed_versions(root)?;
    let raw_constraint = ref_constraint.unwrap_or("");
    let Some(constraint) = Constraint::parse(raw_constraint) else {
        return Err(MirroirError::InvalidArchetypeRef {
            value: raw_constraint.to_owned(),
            reason: "not `latest` or `[v]MAJOR[.MINOR[.PATCH]]`".to_owned(),
        }
        .into());
    };
    let mut matches: Vec<InstalledVersion> = entries
        .into_iter()
        .filter_map(|(v, dir)| {
            if constraint.matches(v) {
                Some((v, dir))
            } else {
                None
            }
        })
        .collect();
    matches.sort_by_key(|(v, _)| *v);
    let best = matches.pop().ok_or_else(|| {
        RunnerError::Mirroir(MirroirError::ArchetypeNotFound {
            reference: format!(
                "no installed version matching `{}` at {}",
                ref_constraint.unwrap_or("<any>"),
                root.display(),
            ),
            searched: vec![root.to_path_buf()],
        })
    })?;
    Ok(best.1)
}

/// Triple of (parsed (major,minor,patch), directory name) yielded from a pack root scan.
type InstalledVersion = ((u32, u32, u32), String);

fn read_installed_versions(root: &Path) -> Result<Vec<InstalledVersion>> {
    let Ok(entries) = fs::read_dir(root) else {
        return Err(MirroirError::ArchetypeNotFound {
            reference: format!("pack/archetype root `{}` does not exist", root.display()),
            searched: vec![root.to_path_buf()],
        }
        .into());
    };
    let mut versions = Vec::new();
    for entry in entries {
        let entry = entry.map_err(|source| RunnerError::Io {
            context: format!("walk {}", root.display()),
            source,
        })?;
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let Some(name_os) = path.file_name() else {
            continue;
        };
        let Some(name) = name_os.to_str() else {
            continue;
        };
        if let Some(v) = parse_version_lax(name) {
            versions.push((v, name.to_owned()));
        }
    }
    Ok(versions)
}

/// Parse strings like `1.0.3` or `v1.0.3` into a `(u32, u32, u32)` triple.
/// Returns `None` for incomplete versions (e.g., `1.2`, `v1`).
#[must_use]
pub fn parse_exact_version(s: &str) -> Option<(u32, u32, u32)> {
    let trimmed = s.strip_prefix('v').unwrap_or(s);
    let parts: Vec<&str> = trimmed.split('.').collect();
    if parts.len() != 3 {
        return None;
    }
    let parts_iter = parts.iter().map(|p| p.parse::<u32>().ok());
    let mut iter = parts_iter;
    let major = iter.next()??;
    let minor = iter.next()??;
    let patch = iter.next()??;
    Some((major, minor, patch))
}

/// Returns `Some(true)` when `resolved_version` satisfies the `@<version>`
/// `constraint`, `Some(false)` when it parses but violates it, or `None` when
/// the resolved version isn't semver-parseable or the constraint does not
/// parse (the caller then relies on the checksum comparison). Used by the lockfile freshness check.
pub fn version_satisfies_constraint(resolved_version: &str, constraint: &str) -> Option<bool> {
    let parsed = parse_version_lax(resolved_version)?;
    Some(Constraint::parse(constraint)?.matches(parsed))
}

/// Parse a directory name as a version. Accepts `1.0.3`, `v1.0.3`, `1.0`,
/// `v1.0`, `1`, `v1`. Missing components default to 0 so they sort correctly.
fn parse_version_lax(s: &str) -> Option<(u32, u32, u32)> {
    let trimmed = s.strip_prefix('v').unwrap_or(s);
    let mut parts = trimmed.split('.');
    let major = parts.next()?.parse::<u32>().ok()?;
    let minor = parts
        .next()
        .and_then(|p| p.parse::<u32>().ok())
        .unwrap_or(0);
    let patch = parts
        .next()
        .and_then(|p| p.parse::<u32>().ok())
        .unwrap_or(0);
    if parts.next().is_some() {
        return None; // 1.2.3.4 is not a version
    }
    Some((major, minor, patch))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_satisfies_constraint_checks_resolved_pin() {
        assert_eq!(version_satisfies_constraint("1.4.0", "v1"), Some(true));
        assert_eq!(version_satisfies_constraint("2.0.0", "v1"), Some(false));
        assert_eq!(version_satisfies_constraint("not-semver", "v1"), None);
    }

    #[test]
    fn a_locked_version_wins_over_the_constraint() {
        assert_eq!(
            VersionRequest::new(Some("1.2.0"), Some("v2")),
            VersionRequest::Locked("1.2.0")
        );
        assert_eq!(
            VersionRequest::new(None, Some("v2")),
            VersionRequest::Constraint(Some("v2"))
        );
    }
}
