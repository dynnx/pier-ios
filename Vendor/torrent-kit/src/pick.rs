//! Which file of a torrent to play.
//!
//! The rules follow the Pier apps' own picker for debrid services: a file that
//! names another episode is never played, and when the wanted episode cannot be
//! told, that is an error and not a guess.

use std::sync::LazyLock;

use regex::Regex;

use crate::error::{Error, Result};

#[derive(Debug, Clone)]
pub struct File {
    pub idx: usize,
    /// Path inside the torrent, with `/`.
    pub path: String,
    pub length: u64,
}

#[derive(Debug, Clone, Default)]
pub struct Wanted {
    pub file_idx: Option<usize>,
    pub filename: Option<String>,
    /// Season and episode.
    pub episode: Option<(u32, u32)>,
}

const VIDEO: &[&str] = &[
    "mkv", "mp4", "avi", "mov", "m4v", "webm", "ts", "flv", "wmv", "m2ts", "mts", "mpg", "mpeg",
    "ogv", "ogm", "3gp", "divx",
];
const AUDIO: &[&str] = &[
    "mp3", "flac", "m4a", "m4b", "aac", "ogg", "opus", "wav", "alac",
];

fn rx(pattern: &str) -> Regex {
    Regex::new(pattern).expect("a fixed pattern")
}

static SEASON_EPISODE: LazyLock<Regex> = LazyLock::new(|| {
    rx(
        r"(?i)(?:^|[^a-z0-9])s(\d{1,3})[ ._-]*e(\d{1,4})((?:[ ._-]*e\d{1,4})*)(?:-(\d{1,3})(?:[^a-z0-9]|$))?",
    )
});
static CROSS: LazyLock<Regex> =
    LazyLock::new(|| rx(r"(?i)(?:^|[^a-z0-9])(\d{1,2})x(\d{2,3})(?:[^0-9]|$)"));
static WORDS: LazyLock<Regex> = LazyLock::new(|| {
    rx(r"(?i)season[ ._-]*(\d{1,3})[^0-9]{1,12}(?:episode|ep)[ ._-]*(\d{1,4})(?:[^0-9]|$)")
});
static SEASON_FOLDER: LazyLock<Regex> =
    LazyLock::new(|| rx(r"(?i)(?:^|[^a-z0-9])(?:season|series|s)[ ._-]*0*(\d{1,3})(?:[^0-9]|$)"));
static BARE_EPISODE: LazyLock<Regex> =
    LazyLock::new(|| rx(r"(?i)^(?:e|ep|episode)?[ ._-]*0*(\d{1,4})(?:v\d)?(?:$|[ ._-])"));
// "[Group] Show - 05 [1080p]": counted without seasons.
static DASHED: LazyLock<Regex> =
    LazyLock::new(|| rx(r"(?i) - (?:e|ep|episode)?[ .]?0*(\d{1,4})(?:v\d)?(?:$|[ .\[(])"));
static EPISODE_WORD: LazyLock<Regex> =
    LazyLock::new(|| rx(r"(?i)(?:^|[^a-z0-9])(?:ep|episode)[ ._-]*0*(\d{1,4})(?:[^0-9]|$)"));
static SAMPLE: LazyLock<Regex> = LazyLock::new(|| rx(r"(?i)(?:^|[/._ -])sample(?:[/._ -]|$)"));

fn base(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or(path)
}

fn stem(path: &str) -> &str {
    let base = base(path);
    base.rsplit_once('.').map_or(base, |(stem, _)| stem)
}

fn has_extension(path: &str, known: &[&str]) -> bool {
    base(path)
        .rsplit_once('.')
        .is_some_and(|(_, ext)| known.iter().any(|k| ext.eq_ignore_ascii_case(k)))
}

fn is_video(path: &str) -> bool {
    has_extension(path, VIDEO)
}

fn number(text: &str) -> Option<u32> {
    text.parse().ok()
}

/// What a file name says about itself. No season means it only counts episodes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Span {
    season: Option<u32>,
    first: u32,
    last: u32,
}

impl Span {
    fn one(season: Option<u32>, episode: u32) -> Self {
        Self {
            season,
            first: episode,
            last: episode,
        }
    }

    fn covers(&self, (season, episode): (u32, u32)) -> bool {
        // A show counted without seasons only agrees with the first one: episode 5 of
        // season 2 could be number 17 or 29, and nothing here can tell.
        self.season.unwrap_or(1) == season && (self.first..=self.last).contains(&episode)
    }
}

fn span(path: &str) -> Option<Span> {
    let name = stem(path);
    if let Some(m) = SEASON_EPISODE.captures(name) {
        let first = number(&m[2])?;
        let more = m[3]
            .split(|c: char| !c.is_ascii_digit())
            .filter_map(number)
            .chain(m.get(4).and_then(|m| number(m.as_str())))
            .max()
            .unwrap_or(first);
        return Some(Span {
            season: number(&m[1]),
            first,
            last: if more > first && more - first <= 30 {
                more
            } else {
                first
            },
        });
    }
    for rx in [&*CROSS, &*WORDS] {
        if let Some(m) = rx.captures(name) {
            return Some(Span::one(number(&m[1]), number(&m[2])?));
        }
    }
    // "Season 02/07.mkv": the folder has the season, the file only the number.
    let folder = path.rsplit('/').nth(1).unwrap_or_default();
    let season = SEASON_FOLDER.captures(folder).and_then(|m| number(&m[1]));
    for rx in [&*BARE_EPISODE, &*EPISODE_WORD, &*DASHED] {
        if rx.as_str() == BARE_EPISODE.as_str() && season.is_none() {
            continue;
        }
        if let Some(m) = rx.captures(name) {
            return Some(Span::one(season, number(&m[1])?));
        }
    }
    None
}

fn same_file(a: &str, b: &str) -> bool {
    let a = a.trim_start_matches('/').to_lowercase();
    let b = b
        .replace('\\', "/")
        .trim()
        .trim_start_matches('/')
        .to_lowercase();
    if a.is_empty() || b.is_empty() {
        return false;
    }
    a == b || a.ends_with(&format!("/{b}")) || b.ends_with(&format!("/{a}"))
}

/// The `idx` of the file to play.
pub fn pick(files: &[File], wanted: &Wanted) -> Result<usize> {
    let contradicts = |file: &File| {
        wanted
            .episode
            .is_some_and(|episode| span(&file.path).is_some_and(|s| !s.covers(episode)))
    };

    // A name says more than a number, as long as it fits one file only.
    if let Some(name) = wanted.filename.as_deref() {
        let mut named = files.iter().filter(|f| same_file(&f.path, name));
        if let (Some(file), None) = (named.next(), named.next()) {
            if !contradicts(file) {
                return Ok(file.idx);
            }
        }
    }
    if let Some(file) = wanted
        .file_idx
        .and_then(|idx| files.iter().find(|f| f.idx == idx))
    {
        if wanted.episode.is_none() || (is_video(&file.path) && !contradicts(file)) {
            return Ok(file.idx);
        }
    }

    let videos: Vec<&File> = files.iter().filter(|f| is_video(&f.path)).collect();
    let features: Vec<&File> = videos
        .iter()
        .copied()
        .filter(|f| !SAMPLE.is_match(&f.path))
        .collect();
    let pool = if features.is_empty() {
        videos
    } else {
        features
    };

    if let Some(episode) = wanted.episode {
        let best = |exact: bool| {
            pool.iter()
                .filter(|f| {
                    span(&f.path).is_some_and(|s| {
                        s.covers(episode) && (!exact || (s.season.is_some() && s.first == s.last))
                    })
                })
                .max_by_key(|f| f.length)
                .map(|f| f.idx)
        };
        if let Some(idx) = best(true).or_else(|| best(false)) {
            return Ok(idx);
        }
        // "The.Show.0105.mkv"
        let digits = format!("{:02}{:02}", episode.0, episode.1);
        let compact = pool.iter().find(|f| {
            span(&f.path).is_none()
                && stem(&f.path)
                    .split(|c: char| !c.is_ascii_alphanumeric())
                    .any(|part| part == digits)
        });
        if let Some(file) = compact {
            return Ok(file.idx);
        }
        // One video that says nothing about itself is what the link was for.
        return match pool[..] {
            [only] if !contradicts(only) => Ok(only.idx),
            [] => Err(Error::no_video()),
            _ => Err(Error::episode_not_found()),
        };
    }

    let largest = |list: &[&File]| list.iter().max_by_key(|f| f.length).map(|f| f.idx);
    largest(&pool)
        .or_else(|| {
            let audio: Vec<&File> = files
                .iter()
                .filter(|f| has_extension(&f.path, AUDIO))
                .collect();
            largest(&audio)
        })
        .ok_or_else(Error::no_video)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn files(list: &[(&str, u64)]) -> Vec<File> {
        list.iter()
            .enumerate()
            .map(|(idx, (path, length))| File {
                idx,
                path: path.to_string(),
                length: *length,
            })
            .collect()
    }

    fn episode(season: u32, episode: u32) -> Wanted {
        Wanted {
            episode: Some((season, episode)),
            ..Default::default()
        }
    }

    #[test]
    fn a_film_is_the_largest_video_and_never_the_sample() {
        let list = files(&[
            ("Film/Film.nfo", 900_000),
            ("Film/Sample/film-sample.mkv", 9_000),
            ("Film/Film.2020.1080p.mkv", 8_000),
            ("Film/Extras/Making of.mkv", 700),
            ("Film/Film.iso", 99_999),
        ]);
        assert_eq!(pick(&list, &Wanted::default()), Ok(2));
    }

    #[test]
    fn a_given_number_wins_without_an_episode() {
        let list = files(&[("a.mkv", 10), ("b.mkv", 20), ("c.srt", 1)]);
        let idx = |i| Wanted {
            file_idx: Some(i),
            ..Default::default()
        };
        assert_eq!(pick(&list, &idx(0)), Ok(0));
        assert_eq!(pick(&list, &idx(2)), Ok(2));
        // A number that does not exist falls back to the film.
        assert_eq!(pick(&list, &idx(9)), Ok(1));
    }

    #[test]
    fn a_name_wins_over_a_number() {
        let list = files(&[("Pack/a.mkv", 10), ("Pack/b.mkv", 20)]);
        let wanted = Wanted {
            file_idx: Some(1),
            filename: Some("A.mkv".into()),
            episode: None,
        };
        assert_eq!(pick(&list, &wanted), Ok(0));
        // A name that fits two files decides nothing.
        let list = files(&[("One/a.mkv", 10), ("Two/a.mkv", 20)]);
        assert_eq!(pick(&list, &wanted), Ok(1));
    }

    #[test]
    fn episodes_are_found_in_every_common_spelling() {
        for (names, wanted, expected) in [
            (vec!["Show.S01E04.mkv", "Show.S01E05.mkv"], (1, 5), 1),
            (vec!["show 1x04.avi", "show 1x05.avi"], (1, 5), 1),
            (
                vec!["Season 1 Episode 4.mp4", "Season 1 Episode 5.mp4"],
                (1, 5),
                1,
            ),
            (
                vec!["Show/Season 01/05.mkv", "Show/Season 02/05 - Name.mkv"],
                (2, 5),
                1,
            ),
            (vec!["Show S2/E04.mkv", "Show S2/E05.mkv"], (2, 5), 1),
            (
                vec![
                    "[Grp] Show - 04 [1080p].mkv",
                    "[Grp] Show - 05v2 [1080p].mkv",
                ],
                (1, 5),
                1,
            ),
            (vec!["Show.S01E01-03.mkv", "Show.S01E04E05.mkv"], (1, 5), 1),
            (vec!["Show.S01E01-03.mkv", "Show.S01E04E05.mkv"], (1, 2), 0),
            (vec!["the.show.0104.mkv", "the.show.0105.mkv"], (1, 5), 1),
            (
                vec!["Show.S01E04-1080p.mkv", "Show.S01E05-1080p.mkv"],
                (1, 5),
                1,
            ),
            (vec!["Show.S10E05.mkv", "Show.S01E05.mkv"], (1, 5), 1),
        ] {
            let list: Vec<_> = names.iter().map(|n| (*n, 5)).collect();
            assert_eq!(
                pick(&files(&list), &episode(wanted.0, wanted.1)),
                Ok(expected),
                "{names:?}"
            );
        }
    }

    #[test]
    fn a_missing_episode_is_an_error_and_not_a_guess() {
        let list = files(&[("Show.S01E04.mkv", 5), ("Show.S01E06.mkv", 9)]);
        assert_eq!(
            pick(&list, &episode(1, 5)).unwrap_err().code,
            "episode_not_found"
        );
        // Not even when the link points at a file that names another one.
        let wanted = Wanted {
            file_idx: Some(1),
            ..episode(1, 5)
        };
        assert_eq!(pick(&list, &wanted).unwrap_err().code, "episode_not_found");
        let list = files(&[("[Grp] Show - 05.mkv", 5), ("[Grp] Show - 06.mkv", 9)]);
        assert_eq!(
            pick(&list, &episode(2, 5)).unwrap_err().code,
            "episode_not_found"
        );
    }

    #[test]
    fn a_number_helps_when_the_names_say_nothing() {
        let list = files(&[("Pilot.mkv", 5), ("The Return.mkv", 9)]);
        let wanted = Wanted {
            file_idx: Some(0),
            ..episode(1, 1)
        };
        assert_eq!(pick(&list, &wanted), Ok(0));
        let one = files(&[("The Return.mkv", 9), ("read.txt", 1)]);
        assert_eq!(pick(&one, &episode(1, 2)), Ok(0));
    }

    #[test]
    fn nothing_to_play_is_an_error() {
        let list = files(&[("setup.exe", 5)]);
        assert_eq!(
            pick(&list, &Wanted::default()).unwrap_err().code,
            "no_video"
        );
        assert_eq!(pick(&list, &episode(1, 1)).unwrap_err().code, "no_video");
        assert_eq!(pick(&[], &Wanted::default()).unwrap_err().code, "no_video");
        let music = files(&[("cover.jpg", 50), ("01.flac", 5), ("02.flac", 6)]);
        assert_eq!(pick(&music, &Wanted::default()), Ok(2));
    }
}
