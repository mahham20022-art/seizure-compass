import 'package:flutter_test/flutter_test.dart';
import 'package:seizure_compass/data/models/assessment_input.dart';
import 'package:seizure_compass/data/models/enums.dart';
import 'package:seizure_compass/data/repositories/example_cases.dart';
import 'package:seizure_compass/domain/scoring/seizure_scoring_engine.dart';

void main() {
  const engine = SeizureScoringEngine();
  ExampleCase ex(String id) => exampleCases.firstWhere((c) => c.id == id);

  test('probabilities sum to 1 and equal the prior with no findings', () {
    final r = engine.score(AssessmentInput());
    final total = r.probabilities.values.fold<double>(0, (a, b) => a + b);
    expect(total, closeTo(1, 1e-9));
    for (final p in r.probabilities.values) {
      expect(p, closeTo(0.25, 1e-9));
    }
  });

  test('convulsive seizure example favours epileptic, left hemisphere', () {
    final r = engine.score(ex('convulsive-seizure').build());
    expect(r.topCategory, EventCategory.epileptic);
    expect(r.probabilities[EventCategory.epileptic]!, greaterThan(0.8));
    expect(r.lateralization.side, Side.left);
    expect(r.calgary.favoursSeizure, isTrue);
  });

  test('PNES example favours PNES despite an epilepsy label', () {
    final r = engine.score(ex('pnes').build());
    expect(r.topCategory, EventCategory.pnes);
  });

  test('convulsive syncope example favours syncope; Calgary negative', () {
    final r = engine.score(ex('convulsive-syncope').build());
    expect(r.topCategory, EventCategory.syncope);
    expect(r.calgary.score, lessThan(1));
    expect(r.patternNotes.any((n) => n.contains('convulsive syncope')), isTrue);
  });

  test('cardiac red flags surface regardless of the differential', () {
    final r = engine.score(ex('cardiac-red-flag').build());
    expect(r.hasCardiacFlag, isTrue);
    expect(r.redFlags.length, greaterThanOrEqualTo(3));
  });

  test('urinary incontinence alone does not move the estimate', () {
    final i = AssessmentInput()..semiologyFindings.add('urinary_incontinence');
    final r = engine.score(i);
    for (final p in r.probabilities.values) {
      expect(p, closeTo(0.25, 1e-9));
    }
  });

  test('ictal weeping favours PNES', () {
    final i = AssessmentInput()..semiologyFindings.add('ictal_weeping');
    expect(engine.score(i).topCategory, EventCategory.pnes);
  });

  test('correlated automatisms are damped', () {
    final one = AssessmentInput()..semiologyFindings.add('lip_smacking');
    final three = AssessmentInput()..semiologyFindings.addAll(['lip_smacking', 'hand_automatisms', 'automatisms']);
    final c = engine.score(three).contributions.where((x) => x.damped).length;
    expect(c, 2);
    expect(engine.score(three).probabilities[EventCategory.epileptic]!,
        greaterThan(engine.score(one).probabilities[EventCategory.epileptic]!));
  });

  test('a raised prolactin also nudges syncope (AAN 2005)', () {
    final i = AssessmentInput()..investigations['prolactin'] = InvestigationResult.abnormal;
    final r = engine.score(i);
    expect(r.probabilities[EventCategory.syncope]!, greaterThan(r.probabilities[EventCategory.pnes]!));
  });

  // ---- LITFL review, Dec 2026: alignment between input, maths and guidance ----

  test("Todd's paresis entered twice counts once", () {
    final both = AssessmentInput()
      ..postictalFindings.add('todd_paralysis')
      ..lateralSigns['todd_side'] = Side.left;
    final one = AssessmentInput()..postictalFindings.add('todd_paralysis');
    final sideOnly = AssessmentInput()..lateralSigns['todd_side'] = Side.left;
    final pBoth = engine.score(both).probabilities[EventCategory.epileptic]!;
    expect(pBoth, closeTo(engine.score(one).probabilities[EventCategory.epileptic]!, 1e-9));
    expect(pBoth, closeTo(engine.score(sideOnly).probabilities[EventCategory.epileptic]!, 1e-9));
    expect(engine.score(both).lateralization.side, Side.right);
  });

  test('head turning and forced version count once', () {
    final both = AssessmentInput()
      ..semiologyFindings.add('head_deviation')
      ..lateralSigns['forced_version'] = Side.right;
    final one = AssessmentInput()..semiologyFindings.add('head_deviation');
    expect(engine.score(both).probabilities[EventCategory.epileptic]!,
        closeTo(engine.score(one).probabilities[EventCategory.epileptic]!, 1e-9));
  });

  test('sleep-related hypermotor with negative video-EEG is not called PNES', () {
    final i = AssessmentInput()
      ..semiologyFindings.addAll(['from_sleep', 'hypermotor_activity', 'bicycling_movements'])
      ..duration = SeizureDuration.brief
      ..investigations['video_eeg'] = InvestigationResult.normal;
    final r = engine.score(i);
    expect(r.topCategory, isNot(EventCategory.pnes));
    expect(r.probabilities[EventCategory.pnes]!, lessThan(0.5));
    expect(r.patternNotes.any((n) => n.startsWith('Conflict:')), isTrue);
  });

  test('negative video-EEG still supports PNES when nothing explains a scalp-negative seizure', () {
    final i = AssessmentInput()
      ..semiologyFindings.addAll(['asynchronous_limb_movements', 'forced_eye_closure'])
      ..investigations['video_eeg'] = InvestigationResult.normal;
    final r = engine.score(i);
    expect(r.topCategory, EventCategory.pnes);
    expect(r.patternNotes.any((n) => n.startsWith('Conflict:')), isFalse);
  });

  test('tonic-clonic movements alone leave onset unknown', () {
    final i = AssessmentInput()..semiologyFindings.addAll(['tonic_phase', 'clonic_phase']);
    final r = engine.score(i);
    expect(r.topLocalization, isNull);
    expect(r.patternNotes.any((n) => n.contains('do not show where the seizure began')), isTrue);
  });

  test('tonic-clonic with an aura localizes to the aura, not generalized', () {
    final i = AssessmentInput()
      ..auraFindings.add('epigastric_rising')
      ..semiologyFindings.addAll(['tonic_phase', 'clonic_phase']);
    final r = engine.score(i);
    expect(r.topLocalization, LocalizationRegion.temporal);
    expect(r.patternNotes.any((n) => n.contains('do not show where the seizure began')), isFalse);
  });
}
