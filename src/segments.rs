//! Turns a per-window speech mask into merged time ranges.

/// Adds `pad_windows` speech windows before and after every speech window.
pub fn pad_mask(mask: &[bool], pad_windows: usize) -> Vec<bool> {
    if pad_windows == 0 {
        return mask.to_vec();
    }
    let mut padded = mask.to_vec();
    for (i, &speech) in mask.iter().enumerate() {
        if speech {
            let start = i.saturating_sub(pad_windows);
            let end = (i + pad_windows + 1).min(mask.len());
            padded[start..end].fill(true);
        }
    }
    padded
}

/// Converts a speech mask into sorted `(start_sec, end_sec)` ranges.
///
/// Gaps shorter than `min_silence_sec` are merged, so only real pauses are cut,
/// and every range is clamped to `duration`.
pub fn mask_to_ranges(
    mask: &[bool],
    window_sec: f64,
    duration: f64,
    min_silence_sec: f64,
) -> Vec<(f64, f64)> {
    let mut ranges: Vec<(f64, f64)> = Vec::new();
    let mut start: Option<usize> = None;

    for (i, &speech) in mask.iter().enumerate() {
        match (speech, start) {
            (true, None) => start = Some(i),
            (false, Some(s)) => {
                ranges.push((s as f64 * window_sec, i as f64 * window_sec));
                start = None;
            }
            _ => {}
        }
    }
    if let Some(s) = start {
        ranges.push((s as f64 * window_sec, mask.len() as f64 * window_sec));
    }

    // Merge neighbours separated by a pause shorter than min_silence_sec.
    let mut merged: Vec<(f64, f64)> = Vec::with_capacity(ranges.len());
    for (s, e) in ranges {
        if let Some(last) = merged.last_mut() {
            if s - last.1 < min_silence_sec {
                last.1 = e;
                continue;
            }
        }
        merged.push((s, e));
    }

    for range in &mut merged {
        range.0 = range.0.clamp(0.0, duration);
        range.1 = range.1.clamp(0.0, duration);
    }
    merged.retain(|(s, e)| e - s > 0.001);
    merged
}

#[cfg(test)]
mod tests {
    use super::*;

    fn assert_ranges(actual: &[(f64, f64)], expected: &[(f64, f64)]) {
        assert_eq!(actual.len(), expected.len(), "actual: {actual:?}");
        for (a, e) in actual.iter().zip(expected) {
            assert!((a.0 - e.0).abs() < 1e-9, "actual: {actual:?}");
            assert!((a.1 - e.1).abs() < 1e-9, "actual: {actual:?}");
        }
    }

    #[test]
    fn mask_becomes_ranges() {
        let mask = [false, true, true, false, false, true, false];
        assert_ranges(
            &mask_to_ranges(&mask, 0.02, 10.0, 0.0),
            &[(0.02, 0.06), (0.10, 0.12)],
        );
    }

    #[test]
    fn short_gaps_are_merged() {
        let mask = [true, false, true];
        assert_ranges(&mask_to_ranges(&mask, 0.02, 10.0, 0.05), &[(0.0, 0.06)]);
    }

    #[test]
    fn ranges_are_clamped_to_duration() {
        let mask = [false, true, true];
        assert_ranges(&mask_to_ranges(&mask, 0.02, 0.05, 0.0), &[(0.02, 0.05)]);
    }

    #[test]
    fn padding_marks_neighbours() {
        let mask = [false, false, true, false, false];
        assert_eq!(pad_mask(&mask, 1), vec![false, true, true, true, false]);
        assert_eq!(pad_mask(&mask, 2), vec![true, true, true, true, true]);
    }

    #[test]
    fn no_speech_gives_no_ranges() {
        assert!(mask_to_ranges(&[false; 10], 0.02, 1.0, 0.0).is_empty());
    }
}
