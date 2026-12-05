# Pronunciation component: code map

Read-only map of the Pronunciation component of Smart Reading Buddy, as of
2026-10-19 (branch `master`, commit `550d99d` + `7eaf4ae`). Every reference is
`file:line` against that state. Paths are relative to `lib/` unless they start
with `assets/`, `python_scripts/` or `test/`. STT (speech_to_text) internals
are not explained, only where they are called.

## Key findings (read first)

1. **Two different "DTW" things exist.** Real MFCC + DTW scoring lives in
   `core/services/speech/pronunciation_scorer.dart`, but it is **only used for
   Sinhala when the device has no internet**. English is scored by on-device
   STT plus string matching; Sinhala online is scored by Gemini.
2. **`word_attempts.dtw_score` is not a DTW distance.** It's a fixed mapping
   from the verdict: OK 0.9, ALMOST 0.7, WRONG 0.25
   (`features/pronunciation/screens/pronunciation/pronunciation_session_screen.dart:326–332`).
3. **Calibration has no effect on scoring.** The calibration screen is not
   reachable from any screen (route defined, never navigated to), it records
   fixed dummy values (`dtw 0.5`, `rawThreshold 1.0`), and the multiplier it
   saves is never read by any scorer.
4. **Reference templates come from one recording per word**, augmented 19×
   (pitch/speed/noise) in Python. The threshold measures variation of that one
   voice, not across children.
5. **The Python reference builder and the Dart scorer don't compute identical
   MFCCs** (mel scale, log scale, centring, window, FastDTW vs exact DTW). A
   hand-tuned `0.65` threshold scale compensates.
6. **Sinhala Timed Reading does not call Gemini.** It records audio offline for
   manual marking; the Sinhala branch inside `TimedReadingSpeechBridge` is dead
   code. (This corrects an earlier verbal answer that said otherwise.)
7. **Home XP and streak are per grade, not per child.** The `sessions` table has
   no `profile_name` column; `SessionLogger.getTotalXp(grade)` /
   `getStreakDays(grade)` (`core/services/session_logger.dart:687`, `:696`) sum
   every profile on that grade. Per-child analytics use `phoneme_attempts`.

---

## 1. File map

Legend: **active** = on a live code path; **unused** = no importer;
**unreachable** = imported, but no live path reaches it.

### features/pronunciation/

| File | Purpose | Status |
|---|---|---|
| `features/pronunciation/screens/pronunciation/pronunciation_home_screen.dart` | Level list (5 levels) + "Assigned Practice" banner | active |
| `features/pronunciation/screens/pronunciation/pronunciation_session_screen.dart` | One word at a time: mic, VAD auto-stop, scoring, coaching, VMG, saves the session | active |
| `features/pronunciation/screens/pronunciation/session_complete_screen.dart` | Result screen; clears an assigned practice when done | active |
| `features/pronunciation/screens/calibration/calibration_screen.dart` | "Voice calibration" (5 words) | **unreachable** — route `AppRouter.calibration` (`core/router/app_router.dart:68`, `:93`) is never navigated to |
| `features/pronunciation/screens/timed_reading/timed_reading_home_screen.dart` | Timed Reading home | active |
| `features/pronunciation/screens/timed_reading/reading_screen.dart` | Timed Reading: read units aloud (EN STT / SI offline recording) | active |
| `features/pronunciation/screens/timed_reading/miscue_marking_screen.dart` | Manual miscue marking (plays Sinhala recordings back) | active |
| `features/pronunciation/screens/timed_reading/results_screen.dart` | Timed Reading results + BLE reaction | active |
| `features/pronunciation/screens/timed_reading/repeated_reading_challenge_screen.dart` | Repeated-reading challenge | active |
| `features/pronunciation/services/coaching_strategy.dart` | Graduated coaching per failed attempt | active |
| `features/pronunciation/services/phoneme_substitution_analyzer.dart` | PEPA: expected-vs-produced substitution extraction | active |
| `features/pronunciation/services/calibration_service.dart` | Calibration multiplier maths + storage | **unreachable** (only the calibration screen uses it) |
| `features/pronunciation/services/stt_pronunciation_scorer.dart` | Older STT/energy scorer, used only by calibration | **unreachable** (README lists it as unreferenced; it is imported, by the unreachable calibration screen) |
| `features/pronunciation/services/timed_reading_coaching_messages.dart` | Timed Reading coaching texts | active |
| `features/pronunciation/services/word_diff.dart` | Sentence-level word diff for Timed Reading | active |
| `features/pronunciation/data/pronunciation_args.dart` | `PronunciationSessionArgs`, `SessionCompleteArgs` | active |
| `features/pronunciation/data/sinhala_syllables.dart` | Sinhala syllable data | **unused** |
| `features/pronunciation/widgets/phoneme_image_widget.dart` | Mouth-picture guide ("Watch how to say it") | active |
| `features/pronunciation/widgets/level_progress_icon.dart` | Level icon on the home screen | active |
| `features/pronunciation/widgets/vmg_widget.dart` | Painted mouth guide by `vmgType` | **unused** |
| `features/pronunciation/widgets/vmg_mouth_widget.dart` | Animated painted mouth (`VMGType`, `phonemeToVMG`) | **unused** |

### core/services/speech/ (owned by Pronunciation; see `lib/README.md`)

| File | Purpose | Status |
|---|---|---|
| `core/services/speech/hybrid_pronunciation_scorer.dart` | Entry point for all scoring: EN STT path, SI Gemini path, fallbacks | active |
| `core/services/speech/pronunciation_scorer.dart` | MFCC + DTW scorer | active only as **SI no-internet fallback** |
| `core/services/speech/gemini_sinhala_scorer.dart` | Sinhala scoring via Gemini transcription | active (SI online) |
| `core/services/speech/groq_sinhala_scorer.dart` | Sinhala scoring via Groq Whisper | **unused** (only commented-out calls; import kept with `// ignore: unused_import`, hybrid:11–12) |
| `core/services/speech/simple_pronunciation_scorer.dart` | Energy-envelope scorer | active only when **EN STT is unavailable on the device** |
| `core/services/speech/audio_preprocessor.dart` | Trim → noise gate → normalise a WAV in place | active (before Gemini; inside the energy scorer) |
| `core/services/speech/timed_reading_speech_bridge.dart` | EN Timed Reading STT wrapper + SI offline recorder | active (EN STT + `TimedReadingAudioRecorder`); SI Gemini branch is dead code |

### Shared data / models / DAO / services it uses

| File | Purpose |
|---|---|
| `core/data/word_data.dart` | `WordItem` + all EN/SI word lists for grades 3–4 (5 levels each) |
| `core/data/cross_language_phoneme_map.dart` | 14 Sinhala ↔ English phoneme pairs (cross-language analysis) |
| `core/data/substitution_tips.dart` | 24 hand-written parent tips for substitution patterns |
| `core/data/timed_reading_data.dart` | Timed Reading passages |
| `core/models/pronunciation_result.dart` | `PronunciationResult` returned by the scorers |
| `core/models/local_storage.dart` | Profiles (incl. `thresholdMultiplier`), `AssignedPractice` slot |
| `core/models/timed_reading_session.dart` | Timed Reading session model |
| `core/models/word_data.dart` | Older word model — **unused** |
| `core/services/session_logger.dart` | SQLite (`reading_buddy.db`): sessions, attempts, PEPA tables |
| `core/services/cmu_phoneme_lookup.dart` | Offline CMU dictionary subset (`assets/cmu_phonemes_subset.json`) |
| `core/services/practice_suggestion_service.dart` | Turns substitution patterns into parent suggestions + practice words |
| `core/services/ble_command_service.dart` | Smart Buddy BLE commands |
| `core/dao/timed_reading_dao.dart` | Timed Reading tables |
| `features/parent/screens/parent_pronunciation_analytics_screen.dart` | Parent analytics for Pronunciation |
| `features/parent/services/cross_language_analyzer.dart` | Cross-language transfer analysis |
| `features/parent/services/wav_waveform.dart` | Waveform bars for Sound Wave Comparison |
| `features/parent/services/pdf_report_service.dart` | PDF report |
| `python_scripts/1_…5_*.py` | Offline pipeline that builds the MFCC reference templates |

---

## 2. User flow

| Step | Where | Notes |
|---|---|---|
| Home → Pronunciation | `core/screens/home_screen.dart:116` (bottom nav) and `:187` (card) → `AppRouter.pronunciation` | Route table `core/router/app_router.dart:53–55`, `:89` |
| Pronunciation home | `pronunciation_home_screen.dart:21` | Levels from `WordData.levels(grade)` (`:67`, `core/data/word_data.dart:231–242`); assigned-practice banner `:236` |
| Choose a level | `pronunciation_home_screen.dart:205–216` | Words = `WordData.forLevel(grade, key)..shuffle()` → `AppRouter.pronunciationSession` with `PronunciationSessionArgs` |
| Or: assigned practice | `pronunciation_home_screen.dart:43–63` | Words = `PracticeSuggestionService.wordsForPhoneme(...)`, `levelKey: 'assigned_practice'`, `isAssignedPractice: true` |
| Session | `pronunciation_session_screen.dart` (route `app_router.dart:105–107`) | See below |
| Result | `session_complete_screen.dart` (route `app_router.dart:109–111`) | Pushed by `_finish()` `pronunciation_session_screen.dart:556–569`; clears assigned practice at `session_complete_screen.dart:37–39` |

**Mic start / stop in the session** (`pronunciation_session_screen.dart`):

- **Start:** `_onMicTap()` `:206–221`. One tap starts recording, and taps
  while recording do nothing. It calls
  `HybridPronunciationScorer.startRecording(lang:)` (`:216`), arms a 7s ceiling
  timer (`:218`) and subscribes to `amplitudeStream` for VAD (`:220`).
- **VAD auto-stop:** `_onVadSample()` `:227–258`. Amplitude-threshold only:
  ```dart
  if (amplitude >= _vadSpeechThreshold) { _vadHasSpokenOnce = true; _vadSilenceStartedAt = null; return; }
  if (!_vadHasSpokenOnce) return; // still waiting for the child to start
  if (amplitude < _vadSilenceThreshold) {
    _vadSilenceStartedAt ??= DateTime.now();
    if (DateTime.now().difference(_vadSilenceStartedAt!) >= _vadSilenceGrace) {
      if (_isShortWord && elapsed < _minListenDurationForShortWords) return;
      _stopAndScore();
  ```
  Constants `:48–70`: speech ≥ 0.12, silence < 0.06, grace 1300ms, short words
  (≤ 4 letters) can't stop before 1400ms total.
- **Stop + score:** `_stopAndScore()` `:260–424` →
  `HybridPronunciationScorer.stopAndScore(word: pKey, lang, gradeNum, sinhalaScript: word)` (`:278–283`).

**After scoring** (same file):

- NO_SPEECH: BLE `LOUDER`, counts as a fail, overlay hides after 1.8s (`:291–313`).
- Otherwise:
  - BLE `PRAISE` / `RETRY` (`:324`).
  - The attempt is appended to `_allAttempts` (`:326–345`).
  - PEPA substitution (`:349–359`) and word-confusion checks (`:366–376`).
  - Coaching (`:379–384`).
- Advancing (`:395–423`):
  - OK always advances.
  - After 3 fails (`_maxFailsBeforeSkip`, `:40`) a **Skip** button shows; the
    child must tap it.
  - Before that, attempt 2 auto-plays the reference audio, and attempt 3 also
    opens the mouth guide (VMG).
- `_recordFinalResult()` `:426–445`: best verdict per word → correct / almost /
  wrong counts and XP.
- `_finish()` `:465–570`: saves everything (section 11), auto-assigns practice
  (`:588–620`), then opens the result screen.

---

## 3. Audio pipeline

### Recording format

All recorders use the `record` package, **16 kHz, mono, WAV (16-bit PCM)**:

| Recorder | Where | Extra options |
|---|---|---|
| `PronunciationScorer.startRecording` | `core/services/speech/pronunciation_scorer.dart:56–70` | autoGain, echoCancel, noiseSuppress (`:64–66`); file `pron_tmp.wav` |
| `GeminiSinhalaScorer.startRecording` | `core/services/speech/gemini_sinhala_scorer.dart:80–94` | same options; file `pron_gemini.wav` |
| `SimplePronunciationScorer.startRecording` | `core/services/speech/simple_pronunciation_scorer.dart:30` | 16 kHz (`:24`) |
| English WRONG-attempt capture | `core/services/speech/hybrid_pronunciation_scorer.dart:106–~125` (`RecordConfig` ≈`:113–117`) | 1.5s, recorded **after** STT has stopped (`:89`) |
| English live scoring | STT via `_listenOnce()` `hybrid_pronunciation_scorer.dart:273–287` | no WAV file at all (in-memory recognition) |

Amplitude for the VAD comes from `onAmplitudeChanged(100ms)` mapped
`((dBFS + 160) / 160).clamp(0, 1)` (`pronunciation_scorer.dart:74–76`,
`gemini_sinhala_scorer.dart:97–99`), or from STT's sound level
`((level + 5) / 15)` for English (`hybrid_pronunciation_scorer.dart:275–279`).

### AudioPreprocessor (`core/services/speech/audio_preprocessor.dart`)

`process(path)` `:75–114` reads the WAV (finds the `data` chunk, `:85–92`),
then **trim → gate → normalise** and overwrites the file:

| Step | Lines | What it does |
|---|---|---|
| Frames | `:54` | 320 samples = 20ms |
| Trim silence | `_trimSilence` `:140–161` | Drops leading/trailing frames with RMS < 0.02 (`:57`), keeping 1 frame of padding each side |
| Noise gate | `_noiseGate` `:165–179` | Frames with RMS < 0.035 (`:61`) are multiplied by 0.25 (`:62`), not removed |
| Normalise | `_normalize` `:183–200` | Only if peak < 0.5 (`:69`): gain to reach peak 0.7 (`:66`), gain capped 1–6× |
| Rewrite | `_buildWav` `:214–230` | Fixes RIFF and data chunk sizes |

```dart
var processed = _trimSilence(samples);
processed = _noiseGate(processed);
processed = _normalize(processed);
```

**Where it runs:** before Gemini (`gemini_sinhala_scorer.dart:171–173`, skipped
when `skipPreprocessing: true`) and inside the energy scorer
(`simple_pronunciation_scorer.dart:103`). **It does not run before MFCC + DTW**;
the DTW fallback deliberately scores the raw file (`gemini_sinhala_scorer.dart:150–167`).

---

## 4. MFCC

**MFCC is used**, only in `core/services/speech/pronunciation_scorer.dart`
(the Sinhala no-internet fallback). Parameters (`:38–46`), which the comment
says must match `python_scripts/4_build_references.py`:

| Parameter | Value | Line |
|---|---|---|
| Sample rate | 16 000 Hz | `:39` |
| Window length | 400 samples (25ms) | `:41` |
| Hop | 160 samples (10ms) | `:42` |
| Window function | Hann, symmetric `0.5(1 − cos(2πi/(n−1)))` | `_hann` `:284–285` |
| FFT size | 512 (frame zero-padded) | `:40`; radix-2 FFT `_fftInPlace` `:288–319` |
| Spectrum | one-sided **power** spectrum (257 bins) | `:248–250` |
| Mel filters | **128** triangular, HTK mel formula `2595·log10(1+f/700)`, 0–8000 Hz, no area normalisation | `:43`, `_melFilterbank` `:322–351`, `_hz2mel` `:353` |
| Log | natural log `ln(e + 1e-10)` | `:253–257` |
| DCT | DCT-II, orthonormal | `_dct2` `:357–364` |
| Coefficients | **13** (c0 included) | `:44`, `:260` |
| Normalisation | **per-utterance CMVN**: z-score each coefficient across the recording's frames | `:265–279` |
| Deltas | **none** (no Δ / ΔΔ) | — |
| Max length | 250 frames (2.5s); longer audio is cut | `:45`, `:240` |
| Min length | 3200 samples (200ms) else NO_SPEECH | `:46`, `:128` |

```dart
// Mel filterbank → log energy
final mel = List<double>.generate(_nMels, (m) {
  double e = 0;
  for (int k = 0; k < ps.length; k++) e += fb[m][k] * ps[k];
  return log(e + 1e-10);
});
// DCT-II (ortho) → first _nMfcc coefficients
out.add(_dct2(mel, _nMfcc));
```

Speech check before MFCC, `_hasSpeech` `:171–198`: RMS ≥ 0.018 and
zero-crossing rate between 0.01 and 0.30.

**Python side** (`python_scripts/4_build_references.py`): `extract_mfcc`
`:54–66` uses `librosa.feature.mfcc(sr=16000, n_mfcc=13, hop_length=160,
n_fft=512, win_length=400)` with librosa defaults, then the same z-score
(`:63–66`). Differences from the Dart code, which the `0.65` threshold scale in
section 5 has to absorb:

- librosa default mel scale is **Slaney** (Dart: HTK);
- librosa uses **dB with 80 dB clipping** (`power_to_db`), Dart uses natural log;
- librosa **centres** frames (pads by n_fft/2), Dart does not;
- librosa's Hann window is **periodic**, Dart's is symmetric.

The other scorers don't use MFCC:

- `SimplePronunciationScorer`: an **RMS energy envelope**. Details in
  section 7.
- Gemini / Groq: the audio is sent to a cloud model and the transcript is
  compared as text.
- English: STT transcript compared as text.

---

## 5. DTW

### Implementation (`core/services/speech/pronunciation_scorer.dart`)

`_dtwNorm(a, b)` `:368–399`: classic full DTW.

| Aspect | Value |
|---|---|
| Local distance | Euclidean distance between two 13-dim MFCC frames (`_euclidean` `:401–408`) |
| Cost matrix | `(n+1)×(m+1)`, `dp[0][0]=0`, others ∞ (`:373–374`) |
| Recurrence | `dp[i][j] = cost + min(dp[i-1][j-1], dp[i-1][j], dp[i][j-1])` (`:376–381`) |
| Path constraints | **none**: no Sakoe-Chiba band or slope limit; O(n·m) |
| Normalisation | total cost ÷ path length, found by a greedy traceback (`:384–398`) |

```dart
for (int i = 1; i <= n; i++) {
  for (int j = 1; j <= m; j++) {
    final cost = _euclidean(a[i - 1], b[j - 1]);
    dp[i][j] = cost + _min3(dp[i-1][j-1], dp[i-1][j], dp[i][j-1]);
  }
}
...
return dp[n][m] / max(pathLen, 1);
```

### Distance → verdict → stars

`_scoreFile` `:117–167`:

```dart
final dist = _dtwNorm(query, ref.mfcc);
final thr  = ref.threshold * _thresholdScale;   // _thresholdScale = 0.65 (:52)
if (dist <= thr)        return DtwScoreDetails(verdict: 'OK', ...);
if (dist <= thr * 1.20) return DtwScoreDetails(verdict: 'ALMOST', ...);
return DtwScoreDetails(verdict: 'WRONG', ...);
```

- A missing reference or any exception gives **WRONG** (`:125`, `:164–165`).
- Stars/XP come from `HybridPronunciationScorer._verdictToFallbackResult`
  (`hybrid_pronunciation_scorer.dart:589–610`): OK = 2★ / 10 XP,
  ALMOST = 1★ / 3 XP, WRONG = 0.
- `DtwScoreDetails` (`:18–23`) also carries `distance` and `okThreshold`, but
  the hybrid fallback only uses `.verdict` (`scoreFromFile`, `:99–105`).

### Where thresholds come from

`python_scripts/4_build_references.py`:

1. `child_01.wav` is the **one original recording** per word
   (`2_organize_wavs.py` copies `wav/*` →
   `dataset/{lang}/{grade}/{word}/child_01.wav`).
2. `3_augment_voices.py` makes `child_02..20` with pitch ±1–3 semitones,
   speed 0.90–1.10× and light noise (recipes ≈`:27–56`, `augment()` `:58–70`).
3. Reference = all 20 MFCCs stretched to the median length and averaged
   (`interpolate_to_length` `:69–78`, `average_mfccs` `:81–85`).
4. Threshold = mean DTW distance from `child_01` to its 19 augmented copies
   × **1.3** (`THRESHOLD_MULTIPLIER` `:43`, `compute_threshold` `:103–112`).
   That DTW is **FastDTW on every 2nd frame** (`FRAME_STEP = 2` `:49`,
   `dtw_distance_normalized` `:90–100`), not the exact DTW used on the phone.
5. Output: `assets/audio/reference/{lang}/grade{3,4}/{word}.json` with keys
   `word, language, grade, threshold, mfcc` (`process_word` `:117–162`), plus
   `assets/audio/reference/thresholds.json` (`:218–233`).

Current assets: si grade3 30 words, si grade4 15, en grade3 30, en grade4 30;
raw thresholds 4.17–5.66. All 45 Sinhala words in `word_data.dart` have a
reference file.

### Loading

`_loadRef` `pronunciation_scorer.dart:415–434` loads
`assets/audio/reference/$lang/$grade/$word.json` (word = the romanised
`pKey`, e.g. `gama`) via `rootBundle`, cached in memory per
`lang/grade/word`.

Separate **reference WAVs** (`assets/audio/words/{lang}/{grade}/{pKey}.wav`)
are used for the "Listen" button (`pronunciation_session_screen.dart:142–157`),
the energy scorer (`simple_pronunciation_scorer.dart:168–178`) and Sound Wave
Comparison (section 9).

---

## 6. Calibration

**Status: not part of the live app.** `CalibrationScreen` has a route
(`core/router/app_router.dart:68`, `:93`) but nothing navigates to it, and
nothing reads the result.

How it would work if opened:

- `features/pronunciation/screens/calibration/calibration_screen.dart`:
  - **Words:** 7 English (`:21–30`) or 7 Sinhala (`:32–40`) calibration words.
  - **Target:** 5 successful words (`_targetWords` `:42`).
  - **Recording:** each word is recorded with `SttPronunciationScorer`
    (`:114`, `:121`).
  - **When done:** `CalibrationService.calculateAndSave` (`:175`), then back to
    Home (`:189–190`).
- `features/pronunciation/services/stt_pronunciation_scorer.dart:151–160`: every
  word that isn't NO_SPEECH or WRONG returns **fixed dummy values**:
  ```dart
  // Dummy values — STT-based scoring doesn't use DTW thresholds.
  return (dtw: 0.5, rawThreshold: 1.0);
  ```
  So no real child recordings or DTW distances are used.
- `features/pronunciation/services/calibration_service.dart`:
  - **Defaults:** EN 0.50, SI 0.55; safety factor 1.15; clamp 0.30–2.00 (`:7–16`).
  - **`calculateAndSave`** (`:75–108`): multiplier = mean(dtw / rawThreshold)
    × 1.15. With the dummy values that's always **0.575**.
  - **Where it's saved:** `LocalStorage.updateMultiplier`
    (`core/models/local_storage.dart:129`), i.e. the profile's
    `thresholdMultiplier` (`:13`).
  - **Per-word rows:** `recordScore` (`:50`) →
    `SessionLogger.saveCalibrationScore` (`core/services/session_logger.dart:718`)
    → table `calibration_data` (`:355`).
  - **`adaptiveRefine`** (`:113–146`): a 90/10 blend with recent rows.
- **Nothing calls `getMultiplier` (`:21`) or `adaptiveRefine`.** The DTW scorer
  uses the constant `_thresholdScale = 0.65` (`pronunciation_scorer.dart:52`).
- `SimplePronunciationScorer.stopAndGetCalibrationScore`
  (`simple_pronunciation_scorer.dart:53`) has no callers.

---

## 7. Hybrid scorer

`core/services/speech/hybrid_pronunciation_scorer.dart`, the only scorer
the screens call.

### Routing

`startRecording(lang)` `:291–328` and `stopAndScore(...)` `:352–500`:

| Case | Start | Score |
|---|---|---|
| `lang == 'si'` | `GeminiSinhalaScorer.startRecording()` `:310–312` | `GeminiSinhalaScorer.stopAndScore` `:381–385` |
| SI, Gemini says `NO_INTERNET` with a file | — | `PronunciationScorer.scoreFromFile` (MFCC+DTW) `:395–399` |
| EN, STT available | `_listenOnce()` (STT) `:316–321` | STT transcript + matching `:413–499` |
| EN, STT unavailable | `SimplePronunciationScorer.startRecording()` `:322–327` | `SimplePronunciationScorer.stopAndScore` `:406–411` |

Commented-out alternatives remain at `:300–308` (DTW, Groq) and `:376–379`
(Groq).

### English verdict logic (`:413–499`)

1. Stop STT, wait 500ms (`:413–415`). If empty with `error_no_match`, **retry
   listening once** for 1.5s (`:428–442`).
2. Empty transcript → **NO_SPEECH**, 0★ (`:455–460`).
3. `_matchesEnglish` (`:506–563`) → **OK**, with stars from STT confidence:
   - **Matching strategies:**
     - **S1** exact / token
     - **S2** phonetic-variant table `_englishPhonetics` (`:151`)
     - **S3** edit distance ≤ 1 (`_editDistanceMatch` `:652`)
     - **S4** similarity ≥ 75% (`_similarityMatch` `:661`)
     - **S5** Soundex (`:700–723`)
   - **Guards on S3 and S4:** `_passesShortWordGuard` `:632–636` requires the
     same first letter for words of ≤ 6 letters. Real-word swaps listed in
     `knownDistinctRealWords` (`:232`, used at `:647`) are rejected.
   - **Stars** (`_starsFromConfidence` `:570–575`): conf ≥ 0.80 or not
     reported → 3★, ≥ 0.55 → 2★, else 1★.
   - **XP** (`:577–584`): 15 / 10 / 5.
4. Else edit distance ≤ 2 or Soundex on the transcript or any token →
   **ALMOST**, 1★, 3 XP (`:474–484`).
5. Else **WRONG**, plus a 1.5s WAV capture *after* STT for parent review
   (`:486–499`, `_recordWrongAttemptAudio` `:106`).

### Sinhala verdict logic

- **Gemini** result → `_verdictToFallbackResult` `:589–610`: OK 2★/10 XP,
  ALMOST 1★/3 XP, NO_SPEECH 0, NO_INTERNET 0, everything else WRONG.
- **Gemini itself returns only OK / WRONG / NO_SPEECH / NO_INTERNET.** It never
  returns ALMOST.

### DTW and STT are not fused

The class doc (`:17–49`) explains that running a WAV recorder alongside STT
starved STT of microphone input, so English never uses DTW. The
`PronunciationResult` fields `sttStrategy`, `dtwDistance`, `dtwVerdict`
(`core/models/pronunciation_result.dart:32–38`) and the matching DB columns
exist but stay null.

### What the screen does with the verdict

`pronunciation_session_screen.dart:291–423`:

- **OK:** advance.
- **ALMOST / WRONG:** retry (fail count + 1).
- **NO_SPEECH:** retry with BLE `LOUDER`.
- After 3 fails a Skip button appears. NO_INTERNET has no special handling
  (`:315–319`) and is treated like a failed try.

### The energy scorer (`core/services/speech/simple_pronunciation_scorer.dart`)

Used only when EN STT is unavailable.

- **Input:** preprocessed audio (`:103`).
- **Features:** RMS envelope, 800-sample frames (50ms, `:26`) with a 400-sample
  hop (`:238`), each envelope divided by its own peak (`:247–252`).
- **Similarity:** the mean of the element-wise product over the shorter
  length, a zero-lag correlation (`:254–260`). Score = 1 − similarity
  (`:225–234`).
- **Thresholds:** OK below 0.38 / 0.45 / 0.50 for words of ≤ 3 / ≤ 5 / longer
  letters (`:159–164`); ALMOST below 1.4× (`:142`).
- **Missing reference WAV:** **OK** (`:115–121`).

---

## 8. External API calls

| Call | Status | File:line | Endpoint / model | Sent | Returned | On failure |
|---|---|---|---|---|---|---|
| Gemini transcription | **active** (Pronunciation, Sinhala) | `core/services/speech/gemini_sinhala_scorer.dart:280–345` | `POST https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key=…` (`:286–289`); models tried in order `gemini-3.5-flash-lite`, `gemini-3.1-flash-lite`, `gemini-3.5-flash`, `gemini-3.6-flash` (`:66–71`) | JSON: text prompt "Transcribe the single Sinhala word… ONLY the Sinhala-script transcription" (`:296–300`) + the **WAV as base64 `inline_data` `audio/wav`** (`:303–306`). Audio is preprocessed first unless skipped (`:171–173`) | Sinhala text from `candidates[0].content.parts[0].text` (`:333–344`), compared to the expected word by exact match, ignoring whitespace and punctuation (`_matches` `:373–382`) | See below |
| Gemini connectivity probe | active | `gemini_sinhala_scorer.dart:103–111` | DNS lookup of `generativelanguage.googleapis.com`, 3s | — | — | false → NO_INTERNET |
| Groq Whisper | **unused** | `core/services/speech/groq_sinhala_scorer.dart:127–150` | `POST https://api.groq.com/openai/v1/audio/transcriptions` (`:128`), model `whisper-large-v3` (`:26`), `language=si` (`:133`), 15s timeout (`:140`) | multipart WAV file | transcript text | NO_INTERNET when offline (`:93`), else WRONG |
| Gemini in Timed Reading bridge | **dead code** | `core/services/speech/timed_reading_speech_bridge.dart:96–139` (uses `ApiKeys.timedReadingGeminiApiKey`, `:119`) | same as above | — | — | Sinhala Timed Reading never calls it; it uses `TimedReadingAudioRecorder` (`features/pronunciation/screens/timed_reading/reading_screen.dart:370–377`, `:418–426`) |

**Gemini failure handling:**

| Case | Lines | Result |
|---|---|---|
| Speech check fails on raw audio | `:163` | NO_SPEECH |
| No internet at the DNS check | `:165–167` | NO_INTERNET with the raw file → hybrid runs **offline MFCC+DTW** |
| Model returns 404 | `:243–247` | Next candidate model |
| Rate-limited (429) | `:255–274` | Waits the server delay (default 20s, `:55`, parser `:351–369`), retries once; `isRetrying` notifier `:53` |
| 25s request timeout | `:183–191` | NO_INTERNET **without** a file, so no DTW; the session treats it as a failed try |
| Any other error (bad key, HTTP ≠ 200, empty reply) | `:192–193` | **WRONG** |

API keys come from `config/api_keys.dart` (gitignored; template
`config/api_keys.example.dart`, which does not list `timedReadingGeminiApiKey`).

No other network calls exist in this component. English STT, MFCC+DTW, the
energy scorer and the CMU lookup are all on-device.

---

## 9. PEPA analytics

PEPA = the per-phoneme error logging and the parent-side analyses built on it.

### 9a. Phoneme attempt log (the base data)

- `SessionLogger.savePhonemeAttempts` (`core/services/session_logger.dart:755–806`)
  writes one row per phoneme of each word in the session, with
  `correct = 1` only if the word's **best** verdict was OK.
- Phonemes come from `WordItem.phonemes` (`core/data/word_data.dart:7`): IPA
  symbols for English, romanised syllable chunks for Sinhala (e.g.
  `['gə','mə']`).
- `getPhonemeStats` (`:808`) aggregates `total` / `incorrect` per phoneme +
  language, ordered by incorrect.

### 9b. Phonological Substitution Pattern Analysis

- **Extraction:** `features/pronunciation/services/phoneme_substitution_analyzer.dart`.
  - **When:** called for WRONG/ALMOST attempts that have a transcript
    (`pronunciation_session_screen.dart:349–359`).
  - **English, both words in the CMU subset:** aligns the expected word's
    ARPAbet against the heard word's ARPAbet (`:54–61`, `_englishCmuPhonemes`
    `:76–86`). It uses `CmuPhonemeLookup`
    (`core/services/cmu_phoneme_lookup.dart`, asset
    `assets/cmu_phonemes_subset.json`).
  - **English, otherwise:** aligns `WordItem.phonemes` against the transcript's
    letters (`_englishLetters` `:118–120`), a coarse proxy.
  - **Sinhala:** aligns `WordItem.phonemes` against the transcript split into
    grapheme clusters (`_sinhalaGraphemeClusters` `:94–114`). This needs a
    Gemini transcript, so offline DTW attempts produce no substitutions.
  - **Alignment:** Levenshtein with backtracking; only the
    **substitution** steps are kept (`_alignSubstitutions` `:127–168`).
    ```dart
    final cheapest = [sub, del, ins].reduce((a, b) => a < b ? a : b);
    if (cheapest == sub) {
      subs.add((expected: expected[i - 1], produced: produced[j - 1]));
      i--; j--;
    }
    ```
- **Storage:** `savePhonemeSubstitutions` (`session_logger.dart:951`) → table
  `phoneme_substitutions` (`:322`).
- **Query:** `getTopSubstitutionPatterns` (`:982`), grouped by
  expected / produced / language, **HAVING COUNT ≥ 3** (default
  `minOccurrences`, `:985`).
- **Tips:** `PracticeSuggestionService.getSuggestions`
  (`core/services/practice_suggestion_service.dart:46–79`) matches each pattern
  to a hand-written tip in `core/data/substitution_tips.dart` (24 entries; a
  pattern with no tip is skipped). It also picks up to 6 practice words
  (`:38`) from `WordData`.
- **Related: word confusion.** A whole valid-word swap, English only, is
  detected by `_detectWordConfusion` (`pronunciation_session_screen.dart:181`)
  → `word_confusions` (`session_logger.dart:335`, `:1017`). It's queried with
  **COUNT ≥ 2** (`:1039–1042`).

### 9c. Cross-Language Phoneme Transfer Analysis

- `features/parent/services/cross_language_analyzer.dart:44–102`.
- **Inputs:** `getPhonemeStats` for `si` and for `en`, plus the 14 pairs in
  `core/data/cross_language_phoneme_map.dart` (`:30`; each pair has a Sinhala
  letter, a romanised sound key and an English IPA symbol).
- **Matching:**
  - Sinhala tokens match by **prefix** on the sound key, and the most specific
    key wins (`_matchesSound` `:108–117`). So `tʃiː` counts for `tʃ`, not `t`.
  - English matches the IPA symbol exactly.
- **Flagged** when both languages have ≥ 3 attempts (`:35`, `:82`) **and** both
  error rates are ≥ 0.4 (`:34`, `:87`). Results are sorted by combined error
  rate.

### 9d. Sound Wave Comparison

- **List:** `_SoundWaveListSheet`
  (`features/parent/screens/parent_pronunciation_analytics_screen.dart:2411`),
  from `SessionLogger.getWrongAttemptsWithAudio`
  (`core/services/session_logger.dart:647`). These are **English WRONG
  attempts only**, the only ones with a saved WAV (section 7).
- **Comparison:** `_SoundWaveComparisonSheet._load` (`:2564–2600`):
  - **Reference:** `assets/audio/words/en/$grade/$word.wav` (`:2577`).
  - **Child:** the saved `audio_path`.
  - Both go through `WavWaveform`.
- **Waveform bars:** `features/parent/services/wav_waveform.dart`:
  - The WAV is split into 60 buckets; each bar is the **peak absolute sample**
    in its bucket (`:72–86`).
  - Bars are scaled to the clip's own peak (`:92–94`).
  - A peak below 800 is flagged `isQuiet` (`:41`).
  - It's a display aid only, with no scoring.
- **Retention:** saved audio is kept for the last 5 sessions
  (`cleanupOldAttemptAudio` `session_logger.dart:589–~640`, called from
  `pronunciation_session_screen.dart:540`).

---

## 10. VMG / mouth visuals

**VMG = "Visual Mouth Guide"** (`features/pronunciation/widgets/vmg_widget.dart:4`).

### Used: `PhonemeImageWidget`

`features/pronunciation/widgets/phoneme_image_widget.dart`

- **Where it shows:** the collapsible "mouth guide" in the session
  (`pronunciation_session_screen.dart:824–880`, widget at `:874–877`). It's
  opened by a tap, or automatically on the 3rd failed attempt (`:403–404`,
  via `CoachingStrategy.forFail`,
  `features/pronunciation/services/coaching_strategy.dart:51–59`).
- **Input:** `WordItem.phonemes` (IPA for English, romanised syllables for
  Sinhala).
- **Animation:** steps through the phonemes every **1200ms**, looping (`_startTimer` `:188–196`).
- **Pictures:** 8 PNGs in `assets/images/mouth/` (asset constants at the top
  of the file).
- **Mapping** (`getImageForPhoneme`):
  1. Exact match on the whole token: Sinhala letters, `th/θ/ð`, `sh/ʃ/ʒ/zh`,
     `ng/ŋ/ch`, and long IPA vowels.
  2. Otherwise **first-character fallback**:

     | First character | Picture |
     |---|---|
     | m b p | closed |
     | f v | teeth on lip |
     | æ ɑ ɒ a | open wide |
     | u ʊ ɔ o | rounded |
     | s z t d n | teeth close |
     | l r ɹ | tongue up |
     | anything else | open-mid |

- **Known mapping issues** (README "To do"):
  - `AO` and `W` should be rounded lips.
  - `DH` should be tongue between the teeth.
  - A syllable like `ðə` falls through to open-mid, because the
    first-character fallback has no `ð` / `θ` case.

### Unused

- `vmg_widget.dart`: `VmgWidget(vmgType)` paints a mouth per
  `WordItem.vmgType` string (`switch` at `:128–150`: `mouth_open_wide`,
  `lips_together`, `teeth_close`, `lips_rounded`, `tongue_teeth`,
  `tongue_back`, `tongue_up`, `teeth_lip`). No importers.
- `vmg_mouth_widget.dart`: `VMGType` enum (`:5`), `VMGAnimationState` (`:20`)
  with jaw / lip / tongue parameters, `targetState()` (`:58`),
  `phonemeToVMG()` (`:89`), and a painter (`:283`). No importers.
- `WordItem.vmgType` (`core/data/word_data.dart:8`) is filled in for every
  word but read by nothing live.

---

## 11. Data storage & parent dashboard

### SQLite tables (`core/services/session_logger.dart`, DB version 19 at `:18`)

| Table | Created | Columns | Written by |
|---|---|---|---|
| `sessions` | `:365` | session_id, grade, language, level_key, level_name, date, total_xp, duration_seconds, correct, almost, wrong, is_assigned_practice, assigned_phoneme (**no profile_name**) | `saveSession` `:521` |
| `word_attempts` | `:382` | id, session_id, word, phonemes, result, attempt_number, dtw_score, audio_path, stt_strategy, dtw_distance, dtw_verdict, recognized_text | `saveWordAttempts` `:551` |
| `phoneme_attempts` | `:310` | profile_name, session_id, word, language, phoneme, correct, timestamp | `savePhonemeAttempts` `:755` |
| `phoneme_substitutions` | `:322` | profile_name, session_id, word, language, expected_phoneme, produced_phoneme, timestamp | `savePhonemeSubstitutions` `:951` |
| `word_confusions` | `:335` | profile_name, session_id, expected_word, confused_word, language, timestamp | `saveWordConfusion` `:1017` |
| `dismissed_practice_history` | `:347` | profile_name, session_id, dismissed_at | `dismissAssignedPracticeHistory` `:1143` |
| `calibration_data` | `:355` | profile_name, word, dtw_score, raw_threshold, date | `saveCalibrationScore` `:718` (calibration only) |

**Per attempt** (`pronunciation_session_screen.dart:326–345`) the screen saves:

- word, the phoneme list, the verdict, the attempt number;
- `dtw_score` = **0.9 / 0.7 / 0.25 by verdict, not a DTW value**;
- `audio_path` (English WRONG only);
- `stt_strategy` / `dtw_distance` / `dtw_verdict` (always null today);
- `recognized_text` (the STT or Gemini transcript).

**Save order** in `_finish()` `:484–540`:

1. `saveSession`
2. `saveWordAttempts`
3. `savePhonemeAttempts`
4. substitutions
5. word confusions
6. audio cleanup

Failures are logged but not shown to the child (`:541–547`).

Per child, outside SQLite: `LocalStorage` (SharedPreferences) holds the
`AssignedPractice` slot (`core/models/local_storage.dart:82`, `:192–222`) and
`thresholdMultiplier`.

### Home dashboard

`core/screens/home_screen.dart:42–43`: `getTotalXp(AppState.grade)` and
`getStreakDays(AppState.grade)`, which are **grade-wide** because `sessions`
has no profile column.

### Parent analytics screen

`features/parent/screens/parent_pronunciation_analytics_screen.dart`, opened
from `core/screens/parent_dashboard_screen.dart`. `_load()` `:81–110` runs:

| Data | Query | Shown as |
|---|---|---|
| Sessions | `getSessionCount` `session_logger.dart:863`: COUNT(DISTINCT session_id) in `phoneme_attempts` | `_StatsRow` `:748` |
| Streak | `getStreakDaysForProfile` `:894`: distinct days in `phoneme_attempts` | `_StatsRow` |
| Word accuracy | `getWordAccuracy` `:876`: MAX(correct) per (session, word) | header / stats |
| Trouble sounds | `getPhonemeStats` `:808` | `_TroubleSoundsCard` `:1148`, `_PhonemeBar` `:1212` (error-rate bar, `:1229`) |
| Cross-language | `CrossLanguageAnalyzer.analyze` | `_CrossLanguagePatternCard` `:958` |
| Accuracy trend | `getSessionAccuracyTimeline` `:920`: correct words / words per session | `_TrendCard` `:905` |
| Sound patterns | `getTopSubstitutionPatterns` `:982` | `_SoundPatternsCard` `:1345`, all-patterns sheet `:1822` |
| Word confusions | `getTopWordConfusions` `:1039` | `_WordConfusionCard` `:1500` |
| Last session review | `getLastSessionWithinDays` `:1167` (≤ 3 days) + `getWordAttemptsForSession` `:1185` | `_LastSessionReviewSheet` `:1599` |
| Practice suggestions | `PracticeSuggestionService.getSuggestions` | `_PracticeSuggestionsCard` `:1957` |
| Assigned history | `getAssignedPracticeHistory` `:1077` | `_AssignedPracticeHistoryCard` `:2111` |
| Wrong attempts with audio | `getWrongAttemptsWithAudio` `:647` | Sound Wave sheets `:2411`, `:2542` |

### PDF report

- **Generated by:** `PdfReportService.generate`
  (`features/parent/services/pdf_report_service.dart:21–34`), called from
  `_exportReport` (`parent_pronunciation_analytics_screen.dart:374–416`) and
  shared via `Printing.sharePdf`.
- **Inputs:** overall accuracy (correct words / total words), session count,
  words practised, phoneme stats, cross-language patterns, substitution
  patterns, and optionally Numbers.
- **Sections** (`pdf_report_service.dart:240–370`):
  1. Child / grade / date header
  2. Overall Accuracy, Total Sessions, Words Practiced
  3. **Top Struggling Phonemes** (phoneme, language, error rate)
  4. **Cross-Language Pattern Findings** (SI and EN error rates)
  5. **Sound Patterns (Substitution Findings)** (expected, produced, language,
     occurrences)
  6. The Numbers section
- **Sinhala text:** labels come from `PdfSiText` through `t(english, sinhala)`.

---

## 12. Assign Practice loop & buddy

### Assign Practice

1. **Parent assigns.**
   - **Manual:** "Assign Practice" button
     (`parent_pronunciation_analytics_screen.dart:1313`) → `_assignPractice`
     `:344–352` → `LocalStorage.setAssignedPractice(profileName, phoneme, language)`
     (`core/models/local_storage.dart:192`). A single slot per child.
   - **Automatic:** at the end of every session, `_autoAssignPracticeIfNeeded`
     (`pronunciation_session_screen.dart:588–620`):
     - picks the most frequent phoneme from WRONG words, or from ALMOST words
       if there were none;
     - **never overwrites** an existing assignment (`:612–613`);
     - does nothing after an all-correct session.
2. **Child sees it.** `PronunciationHomeScreen._loadAssignedPractice`
   (`pronunciation_home_screen.dart:37–41`) shows `_AssignedPracticeBanner`
   (`:236`). Sinhala tokens are shown as script via
   `PracticeSuggestionService.sinhalaScriptFor` (`practice_suggestion_service.dart:102`).
3. **Child practises.** `_startAssignedPractice` (`:43–63`):
   - **Words:** `PracticeSuggestionService.wordsForPhoneme` (`:116`), which uses
     `_practiceWordsFor` (`:129`). That's grade 3 + 4 words containing the
     sound: an exact IPA match for English, a prefix match for Sinhala.
   - **Session flags:** the session runs with `isAssignedPractice: true` and is
     saved with `sessions.is_assigned_practice` / `assigned_phoneme`.
4. **Cleared.** `SessionCompleteScreen` clears the slot when an assigned
   session finishes (`session_complete_screen.dart:37–39`).
5. **History.** `getAssignedPracticeHistory` (`session_logger.dart:1077`); a
   parent can hide entries (`dismissAssignedPracticeHistory` `:1143`).

**`practice_suggestion_service.dart` logic** (`:46–79`): for each substitution
pattern (≥ 3 occurrences) it resolves Sinhala tokens to a sound key
(`_resolveSinhalaSoundKey` `:92`) and finds a tip (`_findTip` `:81`). Patterns
with no tip are skipped. Otherwise it attaches up to 6 practice words.

### BLE buddy commands from Pronunciation

Sent fire-and-forget through `BleCommandService.instance.send(...)`.
`_bleLanguageCode` is `SI` or `EN` (`pronunciation_session_screen.dart:111`).

| When | Command | File:line |
|---|---|---|
| NO_SPEECH | `LOUDER:EN` / `LOUDER:SI` | `pronunciation_session_screen.dart:292` |
| OK | `PRAISE:EN` / `PRAISE:SI` | `pronunciation_session_screen.dart:324` |
| ALMOST / WRONG | `RETRY:EN` / `RETRY:SI` | `pronunciation_session_screen.dart:324` |
| Timed Reading end | `SESSION_END:<lang>` if performed well, else `ENCOURAGE:<lang>` | `features/pronunciation/screens/timed_reading/results_screen.dart:118` |

No command is sent at session start or by `SessionCompleteScreen`.

---

## 13. Numbers link

| Numbers piece | What it reuses | Where |
|---|---|---|
| Number Words | `HybridPronunciationScorer.startRecording(lang: 'en')`, `amplitudeStream` (its own copy of the VAD), `onPartialResult` (response time), `stopAndScore(word: digits, lang: 'en')` | `features/numbers/screens/number_word_session_screen.dart:154–161`, `:200` |
| Number Words checking | `NumberAnswerChecker.check(target, result)` re-checks the `PronunciationResult`: digit or word transcript, and -teen/-ty confusion using CMU phonemes (`CmuPhonemeLookup`, fallback `NumbersData.cmuPhonemes`) | `features/numbers/services/number_answer_checker.dart:135` |
| Rapid Digit Naming | Only `TimedReadingSpeechBridge.checkEnglishSttAvailability()` (a probe `SpeechToText().initialize()`); listening is its own `RanRowListener` with its own `SpeechToText` | `features/numbers/screens/rapid_digit_naming_screen.dart:93`; `core/services/speech/timed_reading_speech_bridge.dart:153–164`; `features/numbers/services/ran_row_listener.dart:20`, `:38` |

Numbers is English-only, so it never touches Gemini, DTW or the energy
scorer (unless English STT is unavailable on the device, in which case
`HybridPronunciationScorer` falls back to the energy scorer for Number Words
too). It saves to its own tables (`number_practice_attempts`), not to the
Pronunciation tables.

---

## 14. Key parameters

| Parameter | Value | File:line |
|---|---|---|
| Levels per grade | 5 (`level1`–`level5`) | `core/data/word_data.dart:215`, `:231–242` |
| Words per level | EN 6; SI grade 3: 6, grade 4: 3 | `core/data/word_data.dart:40–210` |
| Fails before Skip | 3 | `pronunciation_session_screen.dart:40` |
| Max recording | 7s | `pronunciation_session_screen.dart:43` |
| VAD speech / silence | 0.12 / 0.06 | `pronunciation_session_screen.dart:48–49` |
| VAD silence grace | 1300ms | `pronunciation_session_screen.dart:59` |
| Short-word min listen | 1400ms (≤ 4 letters) | `pronunciation_session_screen.dart:69–70` |
| Result overlay hide | 1800ms; reference auto-play 600ms / 2100ms | `pronunciation_session_screen.dart:300`, `:407`, `:416`, `:420` |
| Saved `dtw_score` | OK 0.9, ALMOST 0.7, WRONG 0.25 | `pronunciation_session_screen.dart:326` |
| MFCC sr / win / hop / FFT | 16000 / 400 / 160 / 512 | `pronunciation_scorer.dart:39–42` |
| Mel filters / MFCCs | 128 / 13 | `pronunciation_scorer.dart:43–44` |
| Max frames / min samples | 250 / 3200 | `pronunciation_scorer.dart:45–46` |
| DTW threshold scale | 0.65 (OK); ALMOST ×1.20 | `pronunciation_scorer.dart:52`, `:158` |
| Speech check (DTW) | RMS ≥ 0.018, ZCR 0.01–0.30 | `pronunciation_scorer.dart:176`, `:189` |
| Reference threshold | mean DTW × 1.3, FastDTW, frame step 2 | `python_scripts/4_build_references.py:43`, `:49` |
| Augmentations | 19 per word | `python_scripts/3_augment_voices.py` (`AUGMENTATIONS`) |
| Preprocessor frame | 320 samples (20ms) | `audio_preprocessor.dart:54` |
| Trim / gate thresholds | 0.02 / 0.035 (×0.25) | `audio_preprocessor.dart:57`, `:61–62` |
| Normalise | target peak 0.7 if peak < 0.5, gain ≤ 6× | `audio_preprocessor.dart:66`, `:69`, `:194` |
| Energy scorer frame / hop | 800 / 400 samples | `simple_pronunciation_scorer.dart:26`, `:238` |
| Energy thresholds | 0.38 / 0.45 / 0.50; ALMOST ×1.4 | `simple_pronunciation_scorer.dart:159–164`, `:142` |
| STT stars | ≥ 0.80 → 3★, ≥ 0.55 → 2★, else 1★ (0 = not reported → 3★) | `hybrid_pronunciation_scorer.dart:570–575` |
| XP | 3★ 15, 2★ 10, 1★ 5; fallback OK 10, ALMOST 3 | `hybrid_pronunciation_scorer.dart:577–584`, `:594–599` |
| English match | edit ≤ 1, similarity ≥ 0.75, same first letter for ≤ 6 letters; ALMOST edit ≤ 2 | `hybrid_pronunciation_scorer.dart:632–661`, `:475` |
| STT no-match retry | once, 1.5s | `hybrid_pronunciation_scorer.dart:428–442` |
| WRONG-attempt audio | 1.5s; keep last 5 sessions | `hybrid_pronunciation_scorer.dart:89`; `session_logger.dart:591` |
| Gemini timeout / DNS probe | 25s / 3s | `gemini_sinhala_scorer.dart:315`, `:106` |
| Gemini 429 default wait | 20s, one retry | `gemini_sinhala_scorer.dart:55` |
| Groq timeout (unused) | 15s | `groq_sinhala_scorer.dart:140` |
| Calibration defaults | EN 0.50, SI 0.55, ×1.15, clamp 0.30–2.00, 5 words (unused) | `calibration_service.dart:7–16`; `calibration_screen.dart:42` |
| Mouth guide step | 1200ms | `phoneme_image_widget.dart:191` |
| Substitution / confusion min count | 3 / 2 | `session_logger.dart:985`, `:1042` |
| Cross-language flag | ≥ 3 attempts each, error ≥ 0.4 both | `cross_language_analyzer.dart:34–35` |
| Practice words per suggestion | 6 | `practice_suggestion_service.dart:38` |
| Last-session review window | 3 days | `session_logger.dart:1167` |
| Waveform | 60 bars, quiet peak < 800 | `wav_waveform.dart:41`, `:45` |
