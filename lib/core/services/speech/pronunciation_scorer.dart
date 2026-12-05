import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

// ignore: constant_identifier_names
const String RESULT_NO_SPEECH = 'NO_SPEECH';

/// Full detail behind a DTW verdict — added for
/// HybridPronunciationScorer's English decision-fusion path, which needs
/// the raw distance/threshold to log (not just OK/ALMOST/WRONG) so
/// STT/DTW agreement can be analysed later. [verdict] is exactly what
/// [PronunciationScorer.scoreFromFile] already returned before this
/// existed — nothing about that method's behaviour changed.
class DtwScoreDetails {
  final String verdict; // 'OK' | 'ALMOST' | 'WRONG' | 'NO_SPEECH'
  final double? distance; // null when scoring never reached the DTW step (no ref, NO_SPEECH, error)
  final double? okThreshold; // ref.threshold * _thresholdScale — the OK cutoff [distance] was compared against
  const DtwScoreDetails({required this.verdict, this.distance, this.okThreshold});
}

class _Ref {
  final List<List<double>> mfcc; // [frames][_nMfcc]
  final double threshold;
  const _Ref(this.mfcc, this.threshold);
}

/// Records the child's voice, extracts MFCC features, and compares them to
/// the pre-built reference templates via DTW.  Returns 'OK' | 'ALMOST' | 'WRONG'.
class PronunciationScorer {
  PronunciationScorer._();

  static final _recorder = AudioRecorder();

  // MFCC settings: 16kHz, window 400 (25ms), hop 160 (10ms), FFT 512, mel filters 128, MFCC 13.
  // Python reference script එකේ values එක්කත් මේවා ගැලපෙන්න ඕනේ.
  // ── MFCC parameters — must stay in sync with 4_build_references.py ──────────
  static const int _sr        = 16000;
  static const int _nFft      = 512;   // next power-of-2 ≥ win_length=400
  static const int _winLen    = 400;   // 25 ms
  static const int _hopLen    = 160;   // 10 ms
  static const int _nMels     = 128;
  static const int _nMfcc     = 13;
  static const int _maxFrames = 250;   // cap very long recordings
  static const int _minSamples = 3200; // 200 ms minimum recording

  // OK සීමාව = reference threshold × 0.65; ALMOST සීමාව = ඒක × 1.20.
  // අගය වැඩි කළොත් ලිහිල් වෙනවා, අඩු කළොත් තද වෙනවා.
  // OK gate  = rawThreshold × _thresholdScale
  // ALMOST gate = OK gate × 1.20
  // Raise _thresholdScale if correct words are wrongly rejected.
  // Lower _thresholdScale if wrong words still pass.
  static const double _thresholdScale = 0.65;

  // ── Recording ─────────────────────────────────────────────────────────────────

  // 16kHz mono WAV එකක් record කරනවා.
  // autoGain = හඬ අඩු ළමයින්ගේ volume වැඩි කරනවා, echoCancel = echo අයින් කරනවා,
  // noiseSuppress = පසුබිම් ශබ්දය (fan, පන්තියේ සද්දය) අඩු කරනවා.
  static Future<void> startRecording() async {
    final dir  = await getTemporaryDirectory();
    final path = '${dir.path}/pron_tmp.wav';
    await _recorder.start(
      const RecordConfig(
        encoder:      AudioEncoder.wav,
        sampleRate:   _sr,
        numChannels:  1,
        autoGain:     true,   // normalize quiet voices automatically
        echoCancel:   true,   // remove speaker echo
        noiseSuppress: true,  // suppress fans, traffic, classroom hum
      ),
      path: path,
    );
  }

  // 100ms ට වරක් mic volume (dBFS) එක 0.0–1.0 අගයකට හරවනවා.
  // session screen එකේ VAD auto-stop එක මේක පාවිච්චි කරනවා.
  /// Normalized amplitude 0.0–1.0, sampled every 100 ms.
  /// Only meaningful while recording; returns an empty stream otherwise.
  static Stream<double> get amplitudeStream => _recorder
      .onAmplitudeChanged(const Duration(milliseconds: 100))
      .map((a) => ((a.current + 160) / 160).clamp(0.0, 1.0));

  /// Stops recording, scores the utterance and returns 'OK' | 'ALMOST' | 'WRONG'.
  /// [word] must match the JSON filename (lowercase, romanised for Sinhala).
  /// [lang] is 'en' or 'si'.  [gradeNum] is 3 or 4.
  static Future<String> stopAndScore({
    required String word,
    required String lang,
    required int    gradeNum,
  }) async {
    final path = await _recorder.stop();
    if (path == null) return 'WRONG';
    return (await _scoreFile(path: path, word: word, lang: lang, gradeNum: gradeNum)).verdict;
  }

  /// Scores an already-recorded WAV at [path] instead of stopping this
  /// scorer's own recorder — used by HybridPronunciationScorer's Sinhala
  /// NO_INTERNET fallback, which hands over the raw file CloudSinhalaScorer
  /// already captured rather than making the child record a second time.
  /// [path] must be a raw (unpreprocessed) 16kHz/mono/PCM WAV, same as
  /// what this scorer's own [startRecording] produces — CloudSinhalaScorer
  /// uses an identical RecordConfig, so the MFCC pipeline below sees the
  /// same input shape it was calibrated against either way.
  static Future<String> scoreFromFile({
    required String path,
    required String word,
    required String lang,
    required int    gradeNum,
  }) async =>
      (await scoreDetailsFromFile(path: path, word: word, lang: lang, gradeNum: gradeNum)).verdict;

  /// Same scoring as [scoreFromFile], but also returns the raw distance
  /// and OK threshold behind the verdict — see [DtwScoreDetails].
  static Future<DtwScoreDetails> scoreDetailsFromFile({
    required String path,
    required String word,
    required String lang,
    required int    gradeNum,
  }) =>
      _scoreFile(path: path, word: word, lang: lang, gradeNum: gradeNum);

  // Scoring පියවර: reference load → WAV කියවීම → speech check → MFCC → DTW → threshold compare.
  static Future<DtwScoreDetails> _scoreFile({
    required String path,
    required String word,
    required String lang,
    required int    gradeNum,
  }) async {
    try {
      // 1) වචනයේ reference JSON එක (MFCC + threshold) load කරනවා; නැත්නම් WRONG.
      final ref = await _loadRef(lang, 'grade$gradeNum', word);
      if (ref == null) return const DtwScoreDetails(verdict: 'WRONG');

      // 2) WAV samples කියවනවා. 0.2s (3200 samples) ට අඩු නම් හෝ කතාවක් නැත්නම් NO_SPEECH.
      final samples = _readWav(path);
      if (samples.length < _minSamples) return const DtwScoreDetails(verdict: 'NO_SPEECH');
      if (!_hasSpeech(samples))         return const DtwScoreDetails(verdict: 'NO_SPEECH');

      // 3) ළමයාගේ recording එකේ MFCC ගණනය කරනවා.
      final query = _computeMfcc(samples);
      if (query.isEmpty) return const DtwScoreDetails(verdict: 'WRONG');

      // 4) DTW එකෙන් ළමයාගේ MFCC සහ reference MFCC අතර දුර (distance) ගණනය කරනවා.
      // threshold = reference threshold × 0.65.
      final dist = _dtwNorm(query, ref.mfcc);
      final thr  = ref.threshold * _thresholdScale;

      // ignore: avoid_print
      print('═══ DTW DEBUG ═══');
      // ignore: avoid_print
      print('Word: $word  lang=$lang  grade=$gradeNum');
      // ignore: avoid_print
      print('Query frames : ${query.length}');
      // ignore: avoid_print
      print('Ref frames   : ${ref.mfcc.length}');
      // ignore: avoid_print
      print('DTW distance : ${dist.toStringAsFixed(4)}');
      // ignore: avoid_print
      print('Raw threshold: ${ref.threshold.toStringAsFixed(4)}');
      // ignore: avoid_print
      print('OK  threshold: ${thr.toStringAsFixed(4)}');
      // ignore: avoid_print
      print('ALM threshold: ${(thr * 1.20).toStringAsFixed(4)}');

      // 5) distance ≤ threshold → OK; ≤ threshold × 1.20 → ALMOST; නැත්නම් WRONG.
      if (dist <= thr) {
        print('Result: OK\n════════════════');
        return DtwScoreDetails(verdict: 'OK', distance: dist, okThreshold: thr);
      }
      if (dist <= thr * 1.20) {
        print('Result: ALMOST\n════════════════');
        return DtwScoreDetails(verdict: 'ALMOST', distance: dist, okThreshold: thr);
      }
      print('Result: WRONG\n════════════════');
      return DtwScoreDetails(verdict: 'WRONG', distance: dist, okThreshold: thr);
    } catch (_) {
      return const DtwScoreDetails(verdict: 'WRONG');
    }
  }

  // ── Speech detection ──────────────────────────────────────────────────────────

  // කතාවක් තියෙනවද බලනවා: RMS ≥ 0.018 (නිශ්ශබ්දතාවය නෙවෙයි)
  // සහ ZCR 0.01–0.30 අතර (fan/hum වගේ එක දිගට යන ශබ්ද නෙවෙයි).
  static bool _hasSpeech(List<double> samples) {
    // 1. RMS energy — silence / mic-off recordings are near zero
    double sumSq = 0;
    for (final s in samples) sumSq += s * s;
    final rms = sqrt(sumSq / samples.length);
    if (rms < 0.018) {
      // ignore: avoid_print
      print('⚠️  Speech detection FAILED  RMS=${rms.toStringAsFixed(4)} (too quiet)');
      return false;
    }

    // 2. Zero-crossing rate — pure background hum has very low ZCR,
    //    speech has moderate ZCR (0.01–0.25).
    int zc = 0;
    for (int i = 1; i < samples.length; i++) {
      if ((samples[i - 1] >= 0) != (samples[i] >= 0)) zc++;
    }
    final zcr = zc / samples.length;
    if (zcr < 0.01 || zcr > 0.30) {
      // ignore: avoid_print
      print('⚠️  Speech detection FAILED  ZCR=${zcr.toStringAsFixed(4)} (unusual)');
      return false;
    }

    // ignore: avoid_print
    print('✓  Speech detected  RMS=${rms.toStringAsFixed(4)}  ZCR=${zcr.toStringAsFixed(4)}');
    return true;
  }

  // ── WAV decoding ──────────────────────────────────────────────────────────────

  // WAV file එකේ 'data' chunk එක හොයලා samples −1…1 අගයන් බවට හරවනවා.
  // 16-bit PCM සහ 32-bit float දෙකම support කරනවා.
  static List<double> _readWav(String path) {
    final bytes = File(path).readAsBytesSync();
    final bd    = bytes.buffer.asByteData();

    // Read audio format and bit-depth from the fmt chunk (offsets 20, 34).
    final audioFmt     = bd.getUint16(20, Endian.little); // 1=PCM, 3=float
    final bitsPerSample = bd.getUint16(34, Endian.little);

    // Locate the 'data' sub-chunk (robustly handles non-standard headers).
    int dataStart = 44;
    for (int i = 12; i < bytes.length - 8; i++) {
      if (bytes[i]   == 0x64 && bytes[i+1] == 0x61 &&
          bytes[i+2] == 0x74 && bytes[i+3] == 0x61) {
        dataStart = i + 8;
        break;
      }
    }

    if (audioFmt == 3 && bitsPerSample == 32) {
      // 32-bit IEEE float (iOS may produce this)
      final n = (bytes.length - dataStart) ~/ 4;
      return List.generate(
          n, (i) => bd.getFloat32(dataStart + i * 4, Endian.little));
    }
    // 16-bit PCM (standard on Android and most platforms)
    final n = (bytes.length - dataStart) ~/ 2;
    return List.generate(
        n, (i) => bd.getInt16(dataStart + i * 2, Endian.little) / 32768.0);
  }

  // ── MFCC computation ──────────────────────────────────────────────────────────

  // MFCC: හඬේ හැම frame එකක්ම අංක 13කට (කට/දිව හැඩය) හරවනවා.
  static List<List<double>> _computeMfcc(List<double> y) {
    final win = _hann(_winLen);
    final fb  = _melFilterbank();
    final out = <List<double>>[];

    // frame loop: 25ms window එක 10ms බැගින් ඉදිරියට යනවා; උපරිම frames 250 (2.5s).
    for (int s = 0;
        s + _winLen <= y.length && out.length < _maxFrames;
        s += _hopLen) {
      // Frame → Hann window → zero-pad to _nFft
      final re = List<double>.filled(_nFft, 0.0);
      final im = List<double>.filled(_nFft, 0.0);
      // Hann window එකෙන් frame එක ගුණ කරනවා — දාර smooth කරලා බොරු frequencies නැති කරන්න.
      for (int i = 0; i < _winLen; i++) re[i] = y[s + i] * win[i];
      // FFT: frame එකේ තියෙන frequencies හොයනවා (512 points).
      _fftInPlace(re, im);

      // power spectrum = re² + im² (හැම frequency එකකම ශක්තිය).
      // One-sided power spectrum
      final ps = List<double>.generate(
          _nFft ~/ 2 + 1, (k) => re[k] * re[k] + im[k] * im[k]);

      // mel filters 128ට ශක්තිය එකතු කරලා log ගන්නවා — මිනිස් කනට ඇහෙන විදිහට.
      // Mel filterbank → log energy
      final mel = List<double>.generate(_nMels, (m) {
        double e = 0;
        for (int k = 0; k < ps.length; k++) e += fb[m][k] * ps[k];
        return log(e + 1e-10);
      });

      // DCT එකෙන් mel values 128 → MFCC 13කට හකුළනවා.
      // DCT-II (ortho) → first _nMfcc coefficients
      out.add(_dct2(mel, _nMfcc));
    }

    if (out.isEmpty) return out;

    // CMVN: හැම coefficient එකකින්ම mean අඩු කරලා std එකෙන් බෙදනවා.
    // mic, room, volume වෙනස්කම් අයින් වෙනවා; reference එකත් හැදුවේ මෙහෙමයි.
    // Z-score normalise per coefficient across all frames
    final nF = out.length;
    for (int c = 0; c < _nMfcc; c++) {
      double sum = 0;
      for (int f = 0; f < nF; f++) sum += out[f][c];
      final mean = sum / nF;
      double sq = 0;
      for (int Topic	File	Function / statement	Line(s)
      Routes	core/router/app_router.dart	home / pronunciation / pronunciationSession / pronunciationComplete / numbers	51 / 53 / 54 / 55 / 80
      Routes	core/router/app_router.dart	case pronunciationSession / case pronunciationComplete	105 / 109
      Curriculum	core/data/word_data.dart	class WordItem (word, phonemes) / word lists _grade3En1…_grade4Si5	3 / 40–210
      Curriculum	core/data/word_data.dart	forLevel() / levels()	218 / 231
      VAD	features/pronunciation/screens/pronunciation/pronunciation_session_screen.dart	_maxFailsBeforeSkip = 3 / _maxRecordingDuration = 7s	41 / 45
      VAD	…/pronunciation_session_screen.dart	_vadSpeechThreshold 0.12 / _vadSilenceThreshold 0.06	52 / 53
      VAD	…/pronunciation_session_screen.dart	_vadSilenceGrace 1300ms / _minListenDurationForShortWords 1400ms	64 / 75
      VAD	…/pronunciation_session_screen.dart	_onMicTap() / _onVadSample() / _stopAndScore()	214 / 237 / 271
      Hybrid	core/services/speech/hybrid_pronunciation_scorer.dart	useCloudForSinhala flag (was useGeminiForSinhala)	59
      Hybrid	…/hybrid_pronunciation_scorer.dart	startRecording() routing (if (lang == 'si'))	299 (309)
      Hybrid	…/hybrid_pronunciation_scorer.dart	stopAndScore() → Sinhala→DTW branch	369 (397)
      Hybrid	…/hybrid_pronunciation_scorer.dart	English verdict NO_SPEECH / OK / ALMOST / WRONG	486–533
      Hybrid	…/hybrid_pronunciation_scorer.dart	_matchesEnglish() (5 strategies)	541–603
      Hybrid	…/hybrid_pronunciation_scorer.dart	_passesShortWordGuard() (first letter) / _isKnownDistinctRealWord()	675 / 692
      Hybrid	…/hybrid_pronunciation_scorer.dart	knownDistinctRealWords / _starsFromConfidence()	240 / 612
      MFCC	core/services/speech/pronunciation_scorer.dart	MFCC constants (_sr…_minSamples) / _thresholdScale = 0.65	41–48 / 56
      MFCC	…/pronunciation_scorer.dart	startRecording() RecordConfig / amplitudeStream	63–79 / 83
      DTW	…/pronunciation_scorer.dart	_scoreFile() / final dist = _dtwNorm(query, ref.mfcc)	127 / 149
      DTW	…/pronunciation_scorer.dart	if (dist <= thr) / if (dist <= thr * 1.20)	170 / 174
      MFCC	…/pronunciation_scorer.dart	_hasSpeech() / _readWav()	189 / 222
      MFCC	…/pronunciation_scorer.dart	_computeMfcc() / CMVN loop	255 / 295–309
      MFCC	…/pronunciation_scorer.dart	_hann() / _fftInPlace() / _melFilterbank() / _hz2mel() / _dct2()	314 / 319 / 357 / 388 / 393
      DTW	…/pronunciation_scorer.dart	_dtwNorm() / dp[i][j] = cost + _min3(…) / traceback + normalise	406 / 420 / 426–441
      DTW	…/pronunciation_scorer.dart	_euclidean() / _loadRef()	445 / 463
      Substitution	features/pronunciation/services/phoneme_substitution_analyzer.dart	extract() / _englishCmuPhonemes() (CMU lookup)	47 / 80 (85, 87)
      Substitution	…/phoneme_substitution_analyzer.dart	_alignSubstitutions() Levenshtein / traceback	132 / 155–173
      Session	…/pronunciation_session_screen.dart	_recordFinalResult() / _finish() / _autoAssignPracticeIfNeeded()	449 / 490 / 621
      Complete	features/pronunciation/screens/pronunciation/session_complete_screen.dart	clearAssignedPractice / _accuracy / _grade	39 / 51 / 54
      SQLite	core/services/session_logger.dart	_open() / version: 19	15 / 20
      SQLite	core/services/session_logger.dart	savePhonemeAttempts() (word verdict → phonemes)	761 (791)
      SQLite	core/services/session_logger.dart	getPhonemeStats() SQL	814 (838)
      SQLite	core/services/session_logger.dart	getTopSubstitutionPatterns() minOccurrences = 3 / HAVING COUNT(*) >= ?	991 / 994 / 1013
      Cross-language	features/parent/services/cross_language_analyzer.dart	_strugglingThreshold 0.4 / ≥ 3 tries check / ≥ 40% both check	34 / 84 / 89
      Python	python_scripts/3_augment_voices.py	AUGMENTATIONS (19 recipes) / augment()	29 / 58
      Python	python_scripts/4_build_references.py	THRESHOLD_MULTIPLIER 1.3 / average_mfccs() / compute_threshold() / process_word()	44 / 81 / 103 / 117
      Table 2: Internal API calls
      
      Called from (file:line)	Call	Defined in (file:line)	Purpose
      …/pronunciation_home_screen.dart:39	LocalStorage.getAssignedPractice	core/models/local_storage.dart:208	Read assigned practice
      …/pronunciation_home_screen.dart:48	PracticeSuggestionService.wordsForPhoneme	core/services/practice_suggestion_service.dart:119	Words for assigned sound
      …/pronunciation_home_screen.dart:70, 209	WordData.levels / WordData.forLevel	core/data/word_data.dart:231 / 218	Levels and level words
      …/pronunciation_home_screen.dart:53, 211	Navigator.pushNamed(pronunciationSession)	core/router/app_router.dart:54	Open session screen
      …/pronunciation_session_screen.dart:171	WordData.allWordsForLanguage('en')	core/data/word_data.dart:251	Real-word list (confusion)
      …/pronunciation_session_screen.dart:224, 228	HybridPronunciationScorer.startRecording / .amplitudeStream	…/hybrid_pronunciation_scorer.dart:299 / 73	Start mic, VAD volume
      …/pronunciation_session_screen.dart:290	HybridPronunciationScorer.stopAndScore	…/hybrid_pronunciation_scorer.dart:369	Stop and score word
      …/pronunciation_session_screen.dart:306, 339	BleCommandService.instance.send (LOUDER / PRAISE / RETRY)	core/services/ble_command_service.dart:99	Buddy reaction
      core/screens/home_screen.dart:459	BleCommandService.scanAndConnect	core/services/ble_command_service.dart:35	Connect buddy
      …/pronunciation_session_screen.dart:368	PhonemeSubstitutionAnalyzer.extract	…/phoneme_substitution_analyzer.dart:47	Find sound swaps
      …/pronunciation_session_screen.dart:400–401	CoachingStrategy.forPass / .forFail	features/pronunciation/services/coaching_strategy.dart:25 / 31	Coaching per attempt
      …/pronunciation_session_screen.dart:511	SessionLogger.saveSession	core/services/session_logger.dart:524	Save session row
      …/pronunciation_session_screen.dart:525	SessionLogger.saveWordAttempts	core/services/session_logger.dart:555	Save attempt rows
      …/pronunciation_session_screen.dart:528	SessionLogger.savePhonemeAttempts	core/services/session_logger.dart:761	Save PEPA phoneme rows
      …/pronunciation_session_screen.dart:541	SessionLogger.savePhonemeSubstitutions	core/services/session_logger.dart:960	Save sound swaps
      …/pronunciation_session_screen.dart:555, 571	SessionLogger.saveWordConfusion / .cleanupOldAttemptAudio	core/services/session_logger.dart:1028 / 593	Word swaps, prune audio
      …/pronunciation_session_screen.dart:587	Navigator.pushReplacementNamed(pronunciationComplete)	core/router/app_router.dart:55	Open result screen
      …/pronunciation_session_screen.dart:645, 648	LocalStorage.getAssignedPractice / .setAssignedPractice	core/models/local_storage.dart:208 / 192	Auto-assign practice
      …/session_complete_screen.dart:39	LocalStorage.clearAssignedPractice	core/models/local_storage.dart:222	Clear finished assignment
      …/session_complete_screen.dart:306	Navigator.pushNamedAndRemoveUntil(home)	core/router/app_router.dart:51	Back to Home
      …/hybrid_pronunciation_scorer.dart:312, 398, 423	PronunciationScorer.startRecording / .stopAndScore / .scoreFromFile	…/pronunciation_scorer.dart:63 / 90 / 108	Sinhala MFCC + DTW scoring
      features/parent/screens/parent_pronunciation_analytics_screen.dart:89–91	SessionLogger.getSessionCount / .getStreakDaysForProfile / .getWordAccuracy	core/services/session_logger.dart:871 / 902 / 884	Header stats
      …/parent_pronunciation_analytics_screen.dart:92	SessionLogger.getPhonemeStats	core/services/session_logger.dart:814	Trouble sounds
      …/parent_pronunciation_analytics_screen.dart:93	CrossLanguageAnalyzer.analyze	…/cross_language_analyzer.dart:44	Cross-language patterns
      …/parent_pronunciation_analytics_screen.dart:94	SessionLogger.getSessionAccuracyTimeline	core/services/session_logger.dart:928	Accuracy trend
      …/parent_pronunciation_analytics_screen.dart:97, 450	SessionLogger.getTopSubstitutionPatterns	core/services/session_logger.dart:991	Sound patterns (≥ 3)
      …/parent_pronunciation_analytics_screen.dart:99	SessionLogger.getTopWordConfusions	core/services/session_logger.dart:1050	Word confusions (≥ 2)
      …/parent_pronunciation_analytics_screen.dart:100, 103	SessionLogger.getLastSessionWithinDays / .getWordAttemptsForSession	core/services/session_logger.dart:1178 / 1196	Last session review
      …/parent_pronunciation_analytics_screen.dart:105	PracticeSuggestionService.getSuggestions	core/services/practice_suggestion_service.dart:48	Tips and practice words
      …/parent_pronunciation_analytics_screen.dart:109, 313	SessionLogger.getAssignedPracticeHistory / .dismissAssignedPracticeHistory	core/services/session_logger.dart:1088 / 1154	Assignment history
      …/parent_pronunciation_analytics_screen.dart:111	SessionLogger.getWrongAttemptsWithAudio	core/services/session_logger.dart:651	Sound wave comparison
      …/parent_pronunciation_analytics_screen.dart:112, 357	LocalStorage.getAssignedPractice	core/models/local_storage.dart:208	Active assignment
      …/parent_pronunciation_analytics_screen.dart:349	LocalStorage.setAssignedPractice	core/models/local_storage.dart:192	Parent assigns practice
      features/numbers/screens/number_word_session_screen.dart:154–161, 200	HybridPronunciationScorer.onPartialResult / .startRecording / .amplitudeStream / .stopAndScore	…/hybrid_pronunciation_scorer.dart:88 / 299 / 73 / 369	Record and score number
      features/numbers/screens/number_word_session_screen.dart:207	NumberAnswerChecker.check	features/numbers/servicesf = 0; f < nF; f++) {
        sq += (out[f][c] - mean) * (out[f][c] - mean);
      }
      final std = sqrt(sq / nF) + 1e-8;
      for (int f = 0; f < nF; f++) {
        out[f][c] = (out[f][c] - mean) / std;
      }
    }
    return out;
  }

  // Hann window: 0.5 × (1 − cos(2πi/(n−1))) — කන්දක හැඩය.
  // Hann window of length n
  static List<double> _hann(int n) =>
      List.generate(n, (i) => 0.5 * (1.0 - cos(2 * pi * i / (n - 1))));

  // Radix-2 FFT (Cooley-Tukey). length එක 2 ගේ බලයක් වෙන්න ඕනේ (512).
  // Radix-2 Cooley-Tukey FFT (in-place, length must be a power of 2)
  static void _fftInPlace(List<double> re, List<double> im) {
    final n = re.length;
    // bit-reversal: samples butterfly වලට ගැලපෙන පිළිවෙළට මාරු කරනවා.
    // Bit-reversal permutation
    for (int i = 1, j = 0; i < n; i++) {
      int bit = n >> 1;
      for (; j & bit != 0; bit >>= 1) j ^= bit;
      j ^= bit;
      if (i < j) {
        double t = re[i]; re[i] = re[j]; re[j] = t;
               t = im[i]; im[i] = im[j]; im[j] = t;
      }
    }
    // butterflies: පොඩි DFT එකතු කර කර ලොකු DFT එක හදනවා — O(n log n).
    // Butterfly stages
    for (int len = 2; len <= n; len <<= 1) {
      final ang = -2.0 * pi / len;
      final wRe = cos(ang), wIm = sin(ang);
      for (int i = 0; i < n; i += len) {
        double cRe = 1.0, cIm = 0.0;
        for (int j = 0; j < len >> 1; j++) {
          final uRe = re[i + j], uIm = im[i + j];
          final h   = i + j + (len >> 1);
          final vRe = re[h] * cRe - im[h] * cIm;
          final vIm = re[h] * cIm + im[h] * cRe;
          re[i + j] = uRe + vRe;  im[i + j] = uIm + vIm;
          re[h]     = uRe - vRe;  im[h]     = uIm - vIm;
          final ncRe = cRe * wRe - cIm * wIm;
          cIm = cRe * wIm + cIm * wRe;
          cRe = ncRe;
        }
      }
    }
  }

  // Mel triangular filterbank [_nMels × (_nFft/2 + 1)] — computed once & cached
  static List<List<double>>? _cachedFb;
  // triangular mel filters 128ක් හදනවා (0–8000Hz, HTK formula). එක පාරක් හදලා cache කරනවා.
  static List<List<double>> _melFilterbank() {
    if (_cachedFb != null) return _cachedFb!;

    const fMin = 0.0;
    const fMax = _sr / 2.0;
    final melMin = _hz2mel(fMin), melMax = _hz2mel(fMax);
    final pts = List.generate(
        _nMels + 2,
        (i) => _mel2hz(melMin + i * (melMax - melMin) / (_nMels + 1)));

    final binN = _nFft ~/ 2 + 1;
    final bins = pts
        .map((f) => min((f * _nFft / _sr).round(), binN - 1))
        .toList();

    _cachedFb = List.generate(_nMels, (m) {
      final row = List<double>.filled(binN, 0.0);
      final dLeft  = max(1, bins[m + 1] - bins[m]);
      final dRight = max(1, bins[m + 2] - bins[m + 1]);
      for (int k = bins[m]; k < bins[m + 1]; k++) {
        if (k < binN) row[k] = (k - bins[m]) / dLeft;
      }
      for (int k = bins[m + 1]; k < bins[m + 2]; k++) {
        if (k < binN) row[k] = (bins[m + 2] - k) / dRight;
      }
      return row;
    });
    return _cachedFb!;
  }

  // Hz ↔ mel පරිවර්තනය: mel = 2595 × log10(1 + f/700).
  static double _hz2mel(double f) => 2595.0 * log(1.0 + f / 700.0) / ln10;
  static double _mel2hz(double m)  => 700.0 * (pow(10.0, m / 2595.0) - 1.0);

  // DCT-II (orthonormal): මුල් coefficients nOut ගණන විතරක් ගන්නවා.
  // DCT-II with orthonormal scaling — first [nOut] coefficients
  static List<double> _dct2(List<double> x, int nOut) {
    final n = x.length;
    return List.generate(nOut, (k) {
      double s = 0;
      for (int i = 0; i < n; i++) s += x[i] * cos(pi * k * (i + 0.5) / n);
      return s * (k == 0 ? sqrt(1.0 / n) : sqrt(2.0 / n));
    });
  }

  // ── Classic DTW — O(n·m) — normalised by traceback path length ───────────────

  // DTW: ළමයාගේ MFCC සහ reference MFCC compare කරනවා.
  // කාලය ඇදලා හකුළලා හොඳම ගැලපීම හොයනවා, ඒ නිසා කතා කරන වේගය ගැටලුවක් නැහැ.
  static double _dtwNorm(List<List<double>> a, List<List<double>> b) {
    final n = a.length, m = b.length;
    const inf = double.maxFinite;

    // (n+1)×(m+1) cost table එක; dp[0][0] = 0, අනෙක් ඒවා infinity.
    // Allocate (n+1)×(m+1) DP table
    final dp = List.generate(n + 1, (_) => List<double>.filled(m + 1, inf));
    dp[0][0] = 0.0;

    for (int i = 1; i <= n; i++) {
      for (int j = 1; j <= m; j++) {
        final cost = _euclidean(a[i - 1], b[j - 1]);
        // recurrence: මේ frame දෙකේ cost + (diagonal / උඩ / වම) අතරින් අඩුම අගය.
        // band/window constraint එකක් නැහැ — හැම frame එකක්ම compare කරනවා.
        dp[i][j] = cost + _min3(dp[i-1][j-1], dp[i-1][j], dp[i][j-1]);
      }
    }

    // traceback: ආපස්සට ගිහින් හොඳම path එකේ දිග ගණන් කරනවා.
    // Greedy traceback to count path length
    int pathLen = 0, i = n, j = m;
    while (i > 0 || j > 0) {
      pathLen++;
      if (i == 0) {
        j--;
      } else if (j == 0) {
        i--;
      } else {
        final d3 = dp[i-1][j-1], d1 = dp[i-1][j], d2 = dp[i][j-1];
        if (d3 <= d1 && d3 <= d2) { i--; j--; }
        else if (d1 <= d2)        { i--; }
        else                       { j--; }
      }
    }
    // normalise: total cost ÷ path length — දිග වචන වලට අසාධාරණ නොවෙන්න.
    return dp[n][m] / max(pathLen, 1);
  }

  // frame දෙකක් අතර Euclidean distance (MFCC dimensions 13).
  static double _euclidean(List<double> a, List<double> b) {
    double s = 0;
    for (int i = 0; i < a.length; i++) {
      final d = a[i] - b[i];
      s += d * d;
    }
    return sqrt(s);
  }

  static double _min3(double a, double b, double c) =>
      a < b ? (a < c ? a : c) : (b < c ? b : c);

  // ── Reference JSON loading — in-memory cache ──────────────────────────────────

  static final _cache = <String, _Ref>{};

  // assets/audio/reference/{lang}/{grade}/{word}.json load කරනවා (MFCC + threshold).
  // Python script එකෙන් හැදුවේ; පළමු පාරට පස්සේ memory cache එකේ තියාගන්නවා.
  static Future<_Ref?> _loadRef(String lang, String grade, String word) async {
    final key = '$lang/$grade/$word';
    if (_cache.containsKey(key)) return _cache[key];
    try {
      final raw = await rootBundle
          .loadString('assets/audio/reference/$lang/$grade/$word.json');
      final d = json.decode(raw) as Map<String, dynamic>;
      final mfcc = (d['mfcc'] as List)
          .map((r) =>
              (r as List).map((v) => (v as num).toDouble()).toList())
          .toList();
      final ref = _Ref(mfcc, (d['threshold'] as num).toDouble());
      _cache[key] = ref;
      return ref;
    } catch (_) {
      return null;
    }
  }
}
