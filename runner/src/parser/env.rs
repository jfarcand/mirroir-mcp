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
// ABOUTME: `${VAR}` / `${VAR:-default}` expansion of one string, against a substitution environment.
// ABOUTME: POSIX semantics — empty/unset VAR resolves to the default; names deferred to run time stay as written.

use std::collections::{HashMap, HashSet};
use std::env as std_env;

/// The variables a `${VAR}` placeholder resolves against.
///
/// Built from the process environment, with layers on top. A name marked
/// deferred is a value the run itself produces later — a `spawn:` step's
/// `capture_stdout:` — so load-time expansion leaves its placeholder as
/// written for the step that reads it to expand at dispatch.
#[derive(Debug, Clone, Default)]
pub struct Environment {
    vars: HashMap<String, String>,
    deferred: HashSet<String>,
}

impl Environment {
    /// The process environment. An entry whose name or value is not valid
    /// UTF-8 is left out, so it reads as unset, rather than aborting the run.
    #[must_use]
    pub fn from_process() -> Self {
        let vars = std_env::vars_os()
            .filter_map(|(key, value)| Some((key.into_string().ok()?, value.into_string().ok()?)))
            .collect();
        Self {
            vars,
            deferred: HashSet::new(),
        }
    }

    /// An environment holding exactly `vars`.
    #[cfg(test)]
    #[must_use]
    pub fn from_vars(vars: HashMap<String, String>) -> Self {
        Self {
            vars,
            deferred: HashSet::new(),
        }
    }

    /// Set `name` to `value`, overriding any lower layer.
    pub fn set(&mut self, name: impl Into<String>, value: impl Into<String>) {
        self.vars.insert(name.into(), value.into());
    }

    /// Leave every `${name}` of these names as written.
    pub fn defer(&mut self, names: impl IntoIterator<Item = String>) {
        self.deferred.extend(names);
    }

    /// Expand every placeholder in `text`.
    ///
    /// * `${VAR}` → the value of `VAR`, or the empty string if unset.
    /// * `${VAR:-default}` → the value of `VAR` if set and non-empty, else `default`.
    /// * A deferred name is left as written, default included.
    #[must_use]
    pub fn expand(&self, text: &str) -> String {
        expand_with(text, |name, default| {
            if self.deferred.contains(name) {
                return None;
            }
            Some(match self.vars.get(name) {
                Some(value) if !value.is_empty() => value.clone(),
                _ => default.unwrap_or_default().to_owned(),
            })
        })
    }
}

/// Expand only the placeholders whose name `bound` holds, leaving every other
/// placeholder as written. A `${name:-default}` whose bound value is empty
/// takes its default.
#[must_use]
pub fn expand_bound(text: &str, bound: &HashMap<String, String>) -> String {
    expand_with(text, |name, default| {
        bound.get(name).map(|value| {
            if value.is_empty() {
                default.unwrap_or_default().to_owned()
            } else {
                value.clone()
            }
        })
    })
}

/// Whether `name` is spelled as a placeholder can name it: a letter or `_`,
/// then letters, digits and `_`.
#[must_use]
pub fn is_variable_name(name: &str) -> bool {
    let mut chars = name.chars();
    chars
        .next()
        .is_some_and(|first| first.is_ascii_alphabetic() || first == '_')
        && chars.all(|c| c.is_ascii_alphanumeric() || c == '_')
}

/// Walk `text`, replacing each `${NAME}` / `${NAME:-default}` with what
/// `resolve(name, default)` returns, or keeping the placeholder verbatim when
/// it returns `None`. Text that is not a well-formed placeholder is copied
/// unchanged.
fn expand_with(text: &str, resolve: impl Fn(&str, Option<&str>) -> Option<String>) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(start) = rest.find("${") {
        out.push_str(&rest[..start]);
        let candidate = &rest[start..];
        if let Some((len, name, default)) = parse_placeholder(candidate) {
            match resolve(name, default) {
                Some(value) => out.push_str(&value),
                None => out.push_str(&candidate[..len]),
            }
            rest = &candidate[len..];
        } else {
            out.push_str("${");
            rest = &candidate[2..];
        }
    }
    out.push_str(rest);
    out
}

/// Parse a placeholder at the start of `text` (which begins with `${`):
/// its byte length, its name, and its `:-` default.
fn parse_placeholder(text: &str) -> Option<(usize, &str, Option<&str>)> {
    let body = text.get(2..)?;
    let close = body.find('}')?;
    let inner = &body[..close];
    let (name, default) = match inner.split_once(":-") {
        Some((name, default)) => (name, Some(default)),
        None => (inner, None),
    };
    is_variable_name(name).then_some((close + 3, name, default))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env(pairs: &[(&str, &str)]) -> Environment {
        Environment::from_vars(
            pairs
                .iter()
                .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
                .collect(),
        )
    }

    #[test]
    fn substitutes_set_variable() {
        assert_eq!(
            env(&[("NAME", "world")]).expand("hello ${NAME}"),
            "hello world"
        );
    }

    #[test]
    fn missing_variable_with_no_default_resolves_empty() {
        assert_eq!(env(&[]).expand("hello ${NAME}!"), "hello !");
    }

    #[test]
    fn missing_variable_with_default_uses_default() {
        assert_eq!(env(&[]).expand("${MISSING:-fallback}"), "fallback");
    }

    #[test]
    fn empty_set_variable_uses_default() {
        assert_eq!(
            env(&[("EMPTY", "")]).expand("${EMPTY:-fallback}"),
            "fallback"
        );
    }

    #[test]
    fn set_variable_beats_default() {
        assert_eq!(
            env(&[("VAR", "actual")]).expand("${VAR:-default}"),
            "actual"
        );
    }

    #[test]
    fn handles_login_flow_fixture_lines() {
        let environment = env(&[("TEST_EMAIL", "user@example.com")]);
        assert_eq!(environment.expand("${APP_SCREEN:-LoginDemo}"), "LoginDemo");
        assert_eq!(environment.expand("${TEST_EMAIL}"), "user@example.com");
    }

    #[test]
    fn leaves_unmatched_text_intact() {
        let text = "- tap: \"$NOT_A_PLACEHOLDER\" ${not closed ${1BAD} ${}";
        assert_eq!(env(&[]).expand(text), text);
    }

    #[test]
    fn a_deferred_name_stays_as_written() {
        let mut environment = env(&[("TMPDIR_PATH", "from-the-environment")]);
        environment.defer(["TMPDIR_PATH".to_owned()]);
        for text in ["rm -rf ${TMPDIR_PATH}", "${TMPDIR_PATH:-kept}"] {
            assert_eq!(environment.expand(text), text);
        }
    }

    #[test]
    fn expand_bound_touches_only_bound_names() {
        let bound: HashMap<String, String> = [("dir".to_owned(), "/tmp/x".to_owned())].into();
        assert_eq!(
            expand_bound("cd ${dir} && ls ${OTHER}", &bound),
            "cd /tmp/x && ls ${OTHER}"
        );
    }

    #[test]
    fn variable_names_follow_the_placeholder_grammar() {
        assert!(is_variable_name("tmpdir_path"));
        assert!(is_variable_name("_X1"));
        assert!(!is_variable_name("1x"));
        assert!(!is_variable_name("a-b"));
        assert!(!is_variable_name(""));
    }
}
