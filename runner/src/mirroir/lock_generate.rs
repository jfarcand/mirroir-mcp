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
// ABOUTME: Lockfile generation — resolves every plan archetype ref and records source/version/checksum.
// ABOUTME: Walks the archetype tree for a deterministic sha256 and gathers best-effort git provenance.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

use jiff::Timestamp;
use sha2::{Digest, Sha256};

use crate::error::{Result, RunnerError};
use crate::mirroir::git::gather_git_source;
use crate::mirroir::resolve::{
    ArchetypeOrigin, ResolvedArchetype, pack_version_directory, resolve_archetype,
};
use crate::parser::lockfile::{LockedArchetype, LockedOrigin, Lockfile, ResolvedRecord};
use crate::parser::mirroir::{MirroirConfig, PlanEntrySource};
use crate::parser::version::ArtifactKind;

/// Regenerate the lockfile from scratch: walk every archetype ref in the
/// config, resolve it on disk, gather source/version/checksum info, and build
/// a new [`Lockfile`] in memory. Caller persists it via `write_lockfile`.
///
/// # Errors
///
/// * Anything [`resolve_archetype`] returns.
/// * [`RunnerError::Io`] when computing the directory checksum fails.
pub fn regenerate_lockfile(
    config: &MirroirConfig,
    project_root: &Path,
    home_root: &Path,
) -> Result<Lockfile> {
    let mut archetypes = Vec::new();
    let mut seen_refs: HashSet<String> = HashSet::new();

    for entry in config
        .plan
        .must_pass
        .iter()
        .chain(config.plan.nice_to_pass.iter())
    {
        if let PlanEntrySource::Archetype { reference: r } = &entry.source {
            let reference = r.to_string();
            if !seen_refs.insert(reference.clone()) {
                // Same ref already locked; skip duplicate.
                continue;
            }
            let resolved = resolve_archetype(r, project_root, home_root, None)?;
            let record = build_locked_record(&resolved, home_root)?;
            archetypes.push(LockedArchetype {
                reference,
                resolved: record,
            });
        }
    }

    archetypes.sort_by(|a, b| a.reference.cmp(&b.reference));

    Ok(Lockfile {
        version: ArtifactKind::Lockfile.current(),
        generated_at: Timestamp::now(),
        generated_by: format!("mirroir-run {}", env!("CARGO_PKG_VERSION")),
        archetypes,
    })
}

fn build_locked_record(resolved: &ResolvedArchetype, home_root: &Path) -> Result<ResolvedRecord> {
    let checksum = checksum_directory(&resolved.directory)?;
    match &resolved.origin {
        ArchetypeOrigin::Pack {
            pack,
            name,
            version,
        } => {
            // Provenance is read from the pack checkout `pack install` wrote;
            // a hand-copied install with no `.git` records none.
            let source = gather_git_source(&pack_version_directory(home_root, pack, version)).ok();
            Ok(ResolvedRecord {
                kind: LockedOrigin::Pack,
                pack: Some(pack.clone()),
                name: name.clone(),
                version: Some(version.clone()),
                source,
                checksum,
            })
        }
        ArchetypeOrigin::ProjectLocal { path } => Ok(ResolvedRecord {
            kind: LockedOrigin::ProjectLocal,
            pack: None,
            name: path.clone(),
            version: None,
            source: None,
            checksum,
        }),
        ArchetypeOrigin::UserGlobal { name, version } => Ok(ResolvedRecord {
            kind: LockedOrigin::UserGlobal,
            pack: None,
            name: name.clone(),
            version: Some(version.clone()),
            source: None,
            checksum,
        }),
    }
}

/// The label a checksum in the current encoding carries: the algorithm and
/// the tree encoding, as Subresource Integrity labels a hash with its
/// algorithm. A later encoding takes a new label, so a recorded lock always
/// says how to check it.
pub const CHECKSUM_LABEL: &str = "sha256-v2";

/// The label of the first encoding, which locks recorded before
/// [`CHECKSUM_LABEL`] carry: path, a NUL, then content, unframed.
pub const LEGACY_CHECKSUM_LABEL: &str = "sha256";

/// SHA-256 of all files in `dir` (recursive), in sorted path order, labelled
/// [`CHECKSUM_LABEL`]. Each file contributes its relative path — components
/// joined with `/` whatever the host's separator, as raw bytes — and its
/// content, each preceded by its length as a little-endian `u64`, so no two
/// distinct trees encode alike.
///
/// Generation records the result in each [`ResolvedRecord::checksum`];
/// [`crate::mirroir::lock::enforce_freshness`] recomputes it against the tree
/// on disk, which is what makes an edited archetype fail `--locked` /
/// `--frozen` instead of replaying silently.
///
/// # Errors
///
/// [`RunnerError::Io`] when the directory cannot be walked or a file read.
pub fn checksum_directory(dir: &Path) -> Result<String> {
    let mut hasher = Sha256::new();
    let mut entries: Vec<PathBuf> = Vec::new();
    collect_files(dir, dir, &mut entries)?;
    entries.sort();
    for rel in entries {
        let abs = dir.join(&rel);
        let bytes = fs::read(&abs).map_err(|source| RunnerError::Io {
            context: format!("read for checksum {}", abs.display()),
            source,
        })?;
        let path = portable_path_bytes(&rel);
        hash_framed(&mut hasher, &path);
        hash_framed(&mut hasher, &bytes);
    }
    let digest = hasher.finalize();
    Ok(format!("{CHECKSUM_LABEL}:{}", hex::encode(digest)))
}

/// `dir`'s checksum in the encoding `recorded` is labelled with, so a lock
/// written before the current encoding is still checked as it was written
/// instead of reading as stale. `None` for a label no encoding has.
///
/// # Errors
///
/// [`RunnerError::Io`] when the directory cannot be walked or a file read.
pub fn checksum_directory_as(dir: &Path, recorded: &str) -> Result<Option<String>> {
    match recorded.split_once(':').map(|(label, _)| label) {
        Some(CHECKSUM_LABEL) => checksum_directory(dir).map(Some),
        Some(LEGACY_CHECKSUM_LABEL) => legacy_checksum_directory(dir).map(Some),
        _ => Ok(None),
    }
}

/// The [`LEGACY_CHECKSUM_LABEL`] encoding: each file's relative path as the
/// host spells it, a NUL, then its content.
fn legacy_checksum_directory(dir: &Path) -> Result<String> {
    let mut hasher = Sha256::new();
    let mut entries: Vec<PathBuf> = Vec::new();
    collect_files(dir, dir, &mut entries)?;
    entries.sort();
    for rel in entries {
        let abs = dir.join(&rel);
        let bytes = fs::read(&abs).map_err(|source| RunnerError::Io {
            context: format!("read for checksum {}", abs.display()),
            source,
        })?;
        hasher.update(rel.to_string_lossy().as_bytes());
        hasher.update([0u8]);
        hasher.update(&bytes);
    }
    Ok(format!(
        "{LEGACY_CHECKSUM_LABEL}:{}",
        hex::encode(hasher.finalize())
    ))
}

/// `rel`'s components as raw bytes joined with `/`: the same tree encodes the
/// same on every host.
fn portable_path_bytes(rel: &Path) -> Vec<u8> {
    let mut bytes = Vec::new();
    for (index, component) in rel.components().enumerate() {
        if index > 0 {
            bytes.push(b'/');
        }
        bytes.extend_from_slice(component.as_os_str().as_encoded_bytes());
    }
    bytes
}

/// Feed `bytes` to `hasher` behind its length.
fn hash_framed(hasher: &mut Sha256, bytes: &[u8]) {
    hasher.update((bytes.len() as u64).to_le_bytes());
    hasher.update(bytes);
}

fn collect_files(root: &Path, current: &Path, out: &mut Vec<PathBuf>) -> Result<()> {
    let entries = fs::read_dir(current).map_err(|source| RunnerError::Io {
        context: format!("read_dir {}", current.display()),
        source,
    })?;
    for entry in entries {
        let entry = entry.map_err(|source| RunnerError::Io {
            context: format!("walk {}", current.display()),
            source,
        })?;
        let path = entry.path();
        if path.is_dir() {
            collect_files(root, &path, out)?;
        } else if path.is_file() {
            let rel = path.strip_prefix(root).unwrap_or(&path).to_path_buf();
            out.push(rel);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::error::Error as StdError;
    use std::result::Result as StdResult;

    use super::*;

    type TestResult = StdResult<(), Box<dyn StdError>>;

    #[test]
    fn checksum_directory_is_deterministic() -> TestResult {
        let tmp = tempfile::tempdir()?;
        let dir = tmp.path();
        fs::write(dir.join("a.txt"), "alpha")?;
        fs::create_dir(dir.join("sub"))?;
        fs::write(dir.join("sub").join("b.txt"), "beta")?;

        let h1 = checksum_directory(dir)?;
        let h2 = checksum_directory(dir)?;
        assert_eq!(h1, h2);
        assert!(h1.starts_with(&format!("{CHECKSUM_LABEL}:")));

        // Change a byte and verify the checksum changes.
        fs::write(dir.join("a.txt"), "alphaX")?;
        let h3 = checksum_directory(dir)?;
        assert_ne!(h1, h3);
        Ok(())
    }

    /// A path/content split that the separator-only encoding could not tell
    /// apart hashes differently once each part carries its length.
    #[test]
    fn moving_bytes_between_path_and_content_changes_the_checksum() -> TestResult {
        let first = tempfile::tempdir()?;
        fs::write(first.path().join("ab"), "c")?;
        let second = tempfile::tempdir()?;
        fs::write(second.path().join("a"), "bc")?;
        assert_ne!(
            checksum_directory(first.path())?,
            checksum_directory(second.path())?
        );
        Ok(())
    }

    #[test]
    fn nested_paths_encode_with_a_forward_slash() {
        let rel: PathBuf = ["sub", "b.txt"].iter().collect();
        assert_eq!(portable_path_bytes(&rel), b"sub/b.txt");
    }

    /// The encoding is pinned: a change to it invalidates every recorded lock.
    #[test]
    fn the_checksum_encoding_is_stable() -> TestResult {
        let tmp = tempfile::tempdir()?;
        fs::write(tmp.path().join("a.txt"), "alpha")?;
        fs::create_dir(tmp.path().join("sub"))?;
        fs::write(tmp.path().join("sub").join("b.txt"), "beta")?;
        // u64-LE length + `a.txt`, length + `alpha`, length + `sub/b.txt`, length + `beta`.
        let expected = "sha256-v2:af60569eb1f341b7fa4102ca94a06209e81981ade54d649c1961f3d265cbbc1b";
        assert_eq!(checksum_directory(tmp.path())?, expected);
        Ok(())
    }

    /// A lock recorded in the first encoding is still checked in it: the
    /// same tree verifies, an edited one does not, and an unknown label
    /// names no encoding.
    #[test]
    fn a_legacy_checksum_is_checked_in_its_own_encoding() -> TestResult {
        let tmp = tempfile::tempdir()?;
        fs::write(tmp.path().join("a.txt"), "alpha")?;
        // SHA-256 of `a.txt` NUL `alpha`, the first encoding.
        let mut hasher = Sha256::new();
        hasher.update(b"a.txt\0alpha");
        let recorded = format!("sha256:{}", hex::encode(hasher.finalize()));
        assert_eq!(
            checksum_directory_as(tmp.path(), &recorded)?,
            Some(recorded.clone())
        );
        let current = checksum_directory(tmp.path())?;
        assert_eq!(
            checksum_directory_as(tmp.path(), &current)?,
            Some(current.clone())
        );
        fs::write(tmp.path().join("a.txt"), "edited")?;
        assert_ne!(
            checksum_directory_as(tmp.path(), &recorded)?,
            Some(recorded)
        );
        assert_eq!(checksum_directory_as(tmp.path(), "md5:abc")?, None);
        Ok(())
    }
}
