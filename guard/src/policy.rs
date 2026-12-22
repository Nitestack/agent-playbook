//! Policy file: the spawn allowlist, tool deny lists and thread roles.
//!
//! See `policy.example.toml` for an annotated copy of the format.

use serde::de::{Error as _, SeqAccess, Visitor};
use serde::{Deserialize, Deserializer};
use std::collections::BTreeMap;
use std::fmt;

/// A policy that parsed completely. A malformed file never becomes a `Policy`.
pub struct Policy {
    allow: Vec<Allow>,
    deny_global: Vec<String>,
    deny_roles: BTreeMap<String, Vec<String>>,
    threads: BTreeMap<String, String>,
}

/// One `[[allow]]` entry with its defaults applied and `until` parsed.
struct Allow {
    role: String,
    provider: String,
    model: String,
    effort: Option<Vec<String>>,
    /// Shown in the deny text only. It never changes a decision.
    class: Option<String>,
    /// The entry is void at and after this instant.
    until: Option<Timestamp>,
}

/// A UTC instant with nanosecond precision. Ordered by seconds, then nanoseconds.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Timestamp {
    pub secs: i64,
    pub nanos: u32,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawPolicy {
    #[serde(default, deserialize_with = "deserialize_allow")]
    allow: Vec<RawAllow>,
    #[serde(default)]
    deny: RawDeny,
    #[serde(default)]
    threads: BTreeMap<String, String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawAllow {
    role: Option<String>,
    provider: Option<String>,
    model: String,
    effort: Option<Vec<String>>,
    until: Option<String>,
    #[serde(default)]
    class: Option<String>,
}

/// Adds the one-based entry number even when a field fails to deserialize.
fn deserialize_allow<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<Vec<RawAllow>, D::Error> {
    struct AllowEntries;

    impl<'de> Visitor<'de> for AllowEntries {
        type Value = Vec<RawAllow>;

        fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            f.write_str("an array of allow entries")
        }

        fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
            let mut entries = Vec::new();
            while let Some(entry) = seq.next_element().map_err(|e| {
                A::Error::custom(format!(
                    "allow entry {}: {}",
                    entries.len() + 1,
                    e.to_string().trim_end()
                ))
            })? {
                entries.push(entry);
            }
            Ok(entries)
        }
    }

    deserializer.deserialize_seq(AllowEntries)
}

#[derive(Default, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawDeny {
    #[serde(default)]
    global: Vec<String>,
    #[serde(default)]
    roles: BTreeMap<String, Vec<String>>,
}

impl Policy {
    /// Parses and validates the whole file. Any error makes the guard deny.
    pub fn parse(text: &str) -> Result<Policy, String> {
        let raw: RawPolicy = toml::from_str(text).map_err(|e| e.to_string())?;
        let mut allow = Vec::with_capacity(raw.allow.len());
        for (i, entry) in raw.allow.into_iter().enumerate() {
            match entry.class.as_deref() {
                None | Some("standard" | "hard") => {}
                Some(class) => {
                    return Err(format!(
                        "allow entry {}: class: expected \"standard\" or \"hard\", got {class:?}",
                        i + 1
                    ));
                }
            }
            let until = entry
                .until
                .as_deref()
                .map(parse_rfc3339)
                .transpose()
                .map_err(|e| format!("allow entry {}: until: {e}", i + 1))?;
            allow.push(Allow {
                role: entry.role.unwrap_or_else(|| "*".into()),
                provider: entry.provider.unwrap_or_else(|| "*".into()),
                model: entry.model,
                effort: entry.effort,
                class: entry.class,
                until,
            });
        }
        Ok(Policy {
            allow,
            deny_global: raw.deny.global,
            deny_roles: raw.deny.roles,
            threads: raw.threads,
        })
    }

    /// The session role: `PLAYBOOK_ROLE` wins, then the `[threads]` entry for the thread id.
    pub fn session_role(
        &self,
        role_env: Option<String>,
        thread_id: Option<String>,
    ) -> Option<String> {
        role_env.or_else(|| {
            let id = thread_id?;
            self.threads.get(&id).cloned()
        })
    }

    /// True when some unexpired entry matches the spawn. `provider` and `effort`
    /// are `None` when the call did not carry them.
    pub fn allows(
        &self,
        role: &str,
        provider: Option<&str>,
        model: &str,
        effort: Option<&str>,
        now: Timestamp,
    ) -> bool {
        self.allow.iter().any(|a| {
            a.until.is_none_or(|u| now < u)
                && glob(&a.role, role)
                && glob(&a.provider, provider.unwrap_or(""))
                && glob(&a.model, model)
                && a.effort
                    .as_ref()
                    .is_none_or(|list| effort.is_some_and(|e| list.iter().any(|x| x == e)))
        })
    }

    /// What the unexpired entries allow, for the deny text: the entries for
    /// `role`, or all of them when none covers that role. `None` without any live entry.
    pub fn alternatives(&self, role: &str, now: Timestamp) -> Option<String> {
        let live = || {
            self.allow
                .iter()
                .filter(|a| a.until.is_none_or(|u| now < u))
        };
        let list = |entries: Vec<&Allow>| {
            let texts: Vec<String> = entries.iter().map(|a| a.describe()).collect();
            texts.join("; ")
        };
        let own: Vec<&Allow> = live().filter(|a| glob(&a.role, role)).collect();
        if !own.is_empty() {
            return Some(format!("Allowed for this role: {}.", list(own)));
        }
        let all: Vec<&Allow> = live().collect();
        if all.is_empty() {
            return None;
        }
        Some(format!(
            "No entry covers this role. Allowed: {}.",
            list(all)
        ))
    }

    /// The deny pattern that blocks `tool` for this session, described for the message.
    pub fn denied_by(&self, tool: &str, role: Option<&str>) -> Option<String> {
        if let Some(p) = self.deny_global.iter().find(|p| glob(p, tool)) {
            return Some(format!("by global pattern \"{p}\""));
        }
        let role = role?;
        let p = self.deny_roles.get(role)?.iter().find(|p| glob(p, tool))?;
        Some(format!("for role {role} by pattern \"{p}\""))
    }
}

impl Allow {
    fn describe(&self) -> String {
        let mut text = format!(
            "role={} provider={} model={}",
            self.role, self.provider, self.model
        );
        match &self.effort {
            Some(effort) => text += &format!(" effort={}", effort.join("|")),
            None => text += " effort=any",
        }
        if let Some(class) = &self.class {
            text += &format!(" (for {class} tickets)");
        }
        text
    }
}

/// Glob match where `*` matches any run of bytes and `?` matches one byte.
pub fn glob(pattern: &str, text: &str) -> bool {
    let (p, t) = (pattern.as_bytes(), text.as_bytes());
    let (mut pi, mut ti) = (0usize, 0usize);
    let mut star: Option<(usize, usize)> = None;
    while ti < t.len() {
        if pi < p.len() && (p[pi] == b'?' || p[pi] == t[ti]) {
            pi += 1;
            ti += 1;
        } else if pi < p.len() && p[pi] == b'*' {
            star = Some((pi, ti));
            pi += 1;
        } else if let Some((sp, st)) = star {
            pi = sp + 1;
            star = Some((sp, st + 1));
            ti = st + 1;
        } else {
            return false;
        }
    }
    p[pi..].iter().all(|&c| c == b'*')
}

/// Parses `YYYY-MM-DDTHH:MM:SS[.fraction](Z|+00:00|-00:00)` into a `Timestamp`.
/// The fraction is kept to nanoseconds; digits past the ninth are truncated.
/// Any other offset is an error.
pub fn parse_rfc3339(s: &str) -> Result<Timestamp, String> {
    let err = || format!("expected RFC3339 UTC such as 2030-01-31T23:59:59Z, got {s:?}");
    let num = |a: usize, b: usize| {
        s.get(a..b)
            .filter(|t| t.bytes().all(|c| c.is_ascii_digit()))
            .and_then(|t| t.parse::<i64>().ok())
            .ok_or_else(err)
    };
    let shape_ok = s.len() >= 20
        && s.get(4..5) == Some("-")
        && s.get(7..8) == Some("-")
        && matches!(s.get(10..11), Some("T" | "t"))
        && s.get(13..14) == Some(":")
        && s.get(16..17) == Some(":");
    if !shape_ok {
        return Err(err());
    }
    let (y, mo, d) = (num(0, 4)?, num(5, 7)?, num(8, 10)?);
    let (h, mi, se) = (num(11, 13)?, num(14, 16)?, num(17, 19)?);
    let mut rest = s.get(19..).ok_or_else(err)?;
    let mut nanos = 0u32;
    if let Some(frac) = rest.strip_prefix('.') {
        let digits = frac.bytes().take_while(u8::is_ascii_digit).count();
        if digits == 0 {
            return Err(err());
        }
        for (i, b) in frac.bytes().take(digits.min(9)).enumerate() {
            nanos += u32::from(b - b'0') * 10u32.pow(8 - i as u32);
        }
        rest = &frac[digits..];
    }
    let valid = matches!(rest, "Z" | "z" | "+00:00" | "-00:00")
        && (1..=12).contains(&mo)
        && (1..=days_in_month(y, mo)).contains(&d)
        && h <= 23
        && mi <= 59
        && se <= 59;
    if !valid {
        return Err(err());
    }
    Ok(Timestamp {
        secs: days_from_civil(y, mo, d) * 86_400 + h * 3_600 + mi * 60 + se,
        nanos,
    })
}

fn days_in_month(year: i64, month: i64) -> i64 {
    match month {
        2 if (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

/// Days since 1970-01-01 (Howard Hinnant's `days_from_civil`).
fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (month + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn glob_matches_stars_and_question_marks() {
        let cases = [
            ("*", "", true),
            (
                "mcp__*__pull_request_merge",
                "mcp__t3-code__pull_request_merge",
                true,
            ),
            (
                "mcp__*__pull_request_merge",
                "mcp__t3-code__pull_request_read",
                false,
            ),
            ("review-?", "review-a", true),
            ("review-?", "review-ab", false),
            ("model-a", "model-a", true),
            ("model-a", "model-ab", false),
            ("*delegate_task", "mcp__x__delegate_task", true),
        ];
        for (pat, text, want) in cases {
            assert_eq!(glob(pat, text), want, "glob({pat:?}, {text:?})");
        }
    }

    #[test]
    fn fractional_until_expires_at_its_fraction() {
        let policy =
            Policy::parse("[[allow]]\nmodel = \"m\"\nuntil = \"2000-01-01T00:00:00.5Z\"\n")
                .unwrap();
        let at = |nanos| Timestamp {
            secs: 946_684_800,
            nanos,
        };
        assert!(policy.allows("default", None, "m", None, at(499_999_999)));
        assert!(!policy.allows("default", None, "m", None, at(500_000_000)));
    }

    #[test]
    fn shipped_example_policy_parses() {
        assert!(Policy::parse(include_str!("../policy.example.toml")).is_ok());
    }

    #[test]
    fn rfc3339_accepts_utc_and_rejects_the_rest() {
        let at = |secs, nanos| Ok(Timestamp { secs, nanos });
        assert_eq!(parse_rfc3339("1970-01-01T00:00:00Z"), at(0, 0));
        assert_eq!(
            parse_rfc3339("2000-03-01T00:00:00.123z"),
            at(951_868_800, 123_000_000)
        );
        assert_eq!(
            parse_rfc3339("2000-01-01T00:00:00+00:00"),
            at(946_684_800, 0)
        );
        assert_eq!(
            parse_rfc3339("2000-01-01T00:00:00.1234567891Z"),
            at(946_684_800, 123_456_789)
        );
        assert_eq!(
            parse_rfc3339("2000-01-01T00:00:00.5Z"),
            at(946_684_800, 500_000_000)
        );
        for bad in [
            "2030-01-31",
            "2030-01-31T23:59:59+02:00",
            "2030-02-30T00:00:00Z",
            "2030-13-01T00:00:00Z",
            "2030-01-31T23:59:60Z",
            "2030-01-31T23:59:59.Z",
            "2030-01-31 23:59:59Z",
        ] {
            assert!(parse_rfc3339(bad).is_err(), "{bad} should be rejected");
        }
    }
}
