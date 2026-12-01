import 'dart:math' as math;

import '../../data/models/assessment_input.dart';
import '../../data/models/assessment_result.dart';
import '../../data/models/enums.dart';
import '../../data/models/finding_keys.dart';
import 'evidence_weights.dart';

/// Turns a completed [AssessmentInput] into an [AssessmentResult].
///
/// Differential: naive-Bayes in log space. Each category starts at the log
/// of its setting prior; every finding adds its log-likelihood weight
/// (`evidence_weights.dart`); a softmax turns the totals into probabilities.
/// Correlated findings sharing a group are damped (strongest in full, the
/// rest at half weight) so that, for example, three kinds of automatism do
/// not count as three independent pieces of evidence.
///
/// Alongside it the engine computes the validated Calgary Syncope–Seizure
/// Score, cardiac and neurological red flags, a hemisphere estimate from
/// lateralizing signs and named semiology patterns.
///
/// It remains decision support: the weights are the editor's reading of the
/// cited studies, not a model fitted to and validated on patient data.
class SeizureScoringEngine {
  const SeizureScoringEngine();

  static const double _dampFactor = 0.5;

  /// Evidence is tempered (×0.8) and mixed with 5% of a uniform distribution,
  /// so no category is shown above ~96% or below ~1%. Naive Bayes assumes
  /// independent findings and the model is unvalidated, so certainty would
  /// be false precision.
  static const double _temper = 0.8;
  static const double _mix = 0.05;

  /// Below this epileptic probability the localization card names no lobe:
  /// localizing a probable syncope would contradict the differential.
  static const double localizationFloor = 0.3;

  /// Lateralizing signs that are the same clinical finding as a checklist
  /// item. The sign implies the finding, and the finding is counted once
  /// (its own weight), never twice (LITFL review, Dec 2026).
  static const Map<String, String> signFinding = {
    'todd_side': 'todd_paralysis',
    'figure4_extended': 'figure_of_four',
    'unilateral_automatisms': 'hand_automatisms',
    'forced_version': 'head_deviation',
  };

  /// Every finding key, with the findings implied by lateralizing signs.
  static Set<String> effectiveFindings(AssessmentInput input) => {
        ...input.allFindings,
        for (final k in input.lateralSigns.keys)
          if (signFinding[k] != null) signFinding[k]!,
      };

  /// Presentations in which scalp EEG is often normal during a real
  /// epileptic seizure, so a video-EEG "no ictal change" must not be read as
  /// proof of PNES: sleep-related hypermotor (frontal) seizures, and focal
  /// aware seizures without motor features.
  static String? scalpNegativeException(AssessmentInput input, Set<String> f) {
    final fromSleep = f.contains('from_sleep');
    if (fromSleep && (f.contains('hypermotor_activity') || f.contains('bicycling_movements') || f.contains('fencing_posture'))) {
      return 'Sleep-related hypermotor seizures often show no scalp ictal change, so a negative video-EEG weighs '
          'much less here. Judge on the stereotyped semiology and, if needed, repeat recording or intracranial EEG.';
    }
    const motorKeys = {'tonic_phase', 'clonic_phase', 'hypermotor_activity', 'bicycling_movements', 'myoclonic_jerks'};
    final motor = f.any(motorKeys.contains) || input.lateralSigns.isNotEmpty;
    if (input.auraFindings.isNotEmpty && !motor) {
      return 'Focal aware seizures frequently have no scalp EEG correlate, so a negative video-EEG weighs much less here.';
    }
    return null;
  }

  // ---- Context ---------------------------------------------------------------
  //
  // Some findings mean different things in different presentations. Each
  // weight in evidence_weights.dart states the context it was derived in;
  // these rules apply it only there, and every adjusted weight carries its
  // own rationale so the result screen shows why (LITFL review, Dec 2026).

  static const _convulsiveKeys = {'tonic_phase', 'clonic_phase', 'cyanosis', 'stertorous_breathing'};
  static const _bilateralMotorKeys = {
    'tonic_phase', 'clonic_phase', 'hypermotor_activity', 'bicycling_movements', 'asynchronous_limb_movements',
    'side_to_side_head_shaking', 'pelvic_thrusting', 'opisthotonus',
  };
  static const _focalKeys = {
    'automatisms', 'lip_smacking', 'hand_automatisms', 'behavioral_arrest', 'head_deviation', 'eye_deviation',
    'speech_arrest', 'gelastic_laughter', 'dacrystic_crying', 'fencing_posture', 'figure_of_four',
    'ictal_speech_preserved', 'ictal_vomiting',
  };
  static const _presyncopeKeys = {
    'prolonged_standing', 'presyncope_lightheaded', 'presyncope_sweating', 'situational_trigger', 'pallor',
  };

  static bool isSheContext(Set<String> f) =>
      f.contains('from_sleep') &&
      (f.contains('hypermotor_activity') || f.contains('bicycling_movements') || f.contains('fencing_posture'));

  /// Aura, focal semiology or a lateralizing sign: something that points to a
  /// focal epileptic mechanism rather than a global one.
  static bool hasFocalClue(AssessmentInput input, Set<String> f) =>
      input.auraFindings.isNotEmpty ||
      input.lateralSigns.isNotEmpty ||
      f.any(_focalKeys.contains) ||
      isSheContext(f);

  /// Jerks with preserved awareness or after sleep loss and no presyncope:
  /// epileptic myoclonus, which is brief and recovers at once by nature.
  static bool isEpilepticMyoclonus(AssessmentInput input, Set<String> f) =>
      f.contains('myoclonic_jerks') &&
      !f.any(_presyncopeKeys.contains) &&
      (f.contains('ictal_recall') || input.sleepDeprivation == true);

  static EvidenceWeight adjust(String key, EvidenceWeight w, AssessmentInput input, Set<String> f) {
    final convulsive = f.any(_convulsiveKeys.contains);
    final bilateralMotor = f.any(_bilateralMotorKeys.contains);
    final she = isSheContext(f);
    final focal = hasFocalClue(input, f) || isEpilepticMyoclonus(input, f);
    EvidenceWeight to(Map<EventCategory, double> m, String why) =>
        EvidenceWeight(m, why, grade: w.grade, source: w.source, group: w.group);
    const e = EventCategory.epileptic, p = EventCategory.pnes, s = EventCategory.syncope;

    switch (key) {
      case 'ictal_recall':
        if (!bilateralMotor || she) {
          return to({}, 'Recall of the event is expected in focal aware, myoclonic and many frontal seizures; '
              'it favours PNES only after bilateral convulsive movements.');
        }
      case 'immediate_recovery':
        if (!convulsive) {
          return focal
              ? to({}, 'Quick recovery is usual after absence, focal aware and frontal seizures; it argues only '
                  'against a convulsive seizure.')
              : to({s: 0.5, p: 0.3}, 'Quick recovery without a convulsion slightly favours syncope or PNES.');
        }
      case 'myoclonic_jerks':
        if (isEpilepticMyoclonus(input, f)) {
          return to({e: 1.2}, 'Jerks with preserved awareness or after sleep loss, without a presyncopal prodrome, '
              'are epileptic myoclonus (for example juvenile myoclonic epilepsy). Syncopal jerks come with loss of '
              'consciousness after a prodrome.');
        }
      case 'asynchronous_limb_movements':
      case 'side_to_side_head_shaking':
      case 'pelvic_thrusting':
        if (she) {
          return to({p: 0.3}, 'Arising from sleep with hypermotor features, this movement is typical of frontal '
              'seizures and weighs little toward PNES.');
        }
      case 'hypermotor_activity':
        if (she) {
          return to({e: 1.0, p: 0.2}, 'Hypermotor activity arising from sleep is the core of sleep-related '
              'hypermotor epilepsy.');
        }
      case 'bicycling_movements':
        if (she) {
          return to({e: 0.8, p: 0.2}, 'Bicycling arising from sleep fits a frontal hypermotor seizure.');
        }
    }
    return w;
  }

  static EvidenceWeight adjustDuration(SeizureDuration d, EvidenceWeight w, AssessmentInput input, Set<String> f) {
    const e = EventCategory.epileptic, p = EventCategory.pnes, o = EventCategory.otherMimic;
    final bilateralMotor = f.any(_bilateralMotorKeys.contains);
    if (d == SeizureDuration.brief && (hasFocalClue(input, f) || isEpilepticMyoclonus(input, f))) {
      return EvidenceWeight({e: 0.3},
          'Under 30 seconds is typical of absence, myoclonic, focal aware and frontal seizures as well as syncope; '
          'with those features it does not favour syncope.',
          grade: w.grade, source: w.source);
    }
    if (d == SeizureDuration.prolonged && !bilateralMotor) {
      return EvidenceWeight({o: 0.6, p: 0.4, e: -0.2},
          'A non-convulsive event lasting minutes fits migraine aura, TIA, a confusional state or PNES; the link '
          'between long duration and PNES was shown for convulsive events.',
          grade: w.grade, source: w.source);
    }
    return w;
  }

  AssessmentResult score(AssessmentInput input) {
    final priors = settingPriors[input.setting]!;
    final logit = <EventCategory, double>{
      for (final c in EventCategory.values) c: math.log(priors[c]!),
    };

    // ---- gather evidence -------------------------------------------------
    final items = <(String, EvidenceWeight)>[];
    final findings = effectiveFindings(input);
    final scalpException = scalpNegativeException(input, findings);
    for (final key in findings) {
      final w = findingWeights[key];
      if (w != null) items.add((findingLabels[key] ?? key, adjust(key, w, input, findings)));
    }
    for (final sign in lateralizingSigns) {
      if (input.lateralSigns.containsKey(sign.key) && !signFinding.containsKey(sign.key)) {
        items.add((
          sign.label,
          const EvidenceWeight({EventCategory.epileptic: 1.0},
              'A lateralizing motor sign is itself evidence of a focal epileptic seizure.',
              grade: EvidenceGrade.b, source: 'loddenkemper2005', group: 'lateralizing'),
        ));
      }
    }
    if (input.tongueBite != TongueBiteLocation.none) {
      items.add(('${input.tongueBite.label} tongue bite', tongueBiteWeights[input.tongueBite]!));
    }
    if (input.duration != null) {
      items.add(('Duration ${input.duration!.label}',
          adjustDuration(input.duration!, durationWeights[input.duration]!, input, findings)));
    }
    void demo(String key, String label, bool? v) {
      if (v == true) items.add((label, demographicWeights[key]!));
    }

    demo('known_epilepsy', 'Known epilepsy', input.knownEpilepsy);
    demo('psychiatric_disease', 'Psychiatric comorbidity', input.psychiatricDisease);
    demo('previous_similar_attacks', 'Previous similar attacks', input.previousSimilarAttacks);
    demo('medication_nonadherence', 'Medication non-adherence', input.medicationNonAdherence);
    demo('sleep_deprivation', 'Sleep deprivation', input.sleepDeprivation);
    demo('alcohol', 'Alcohol', input.alcohol);
    demo('drug_use', 'Drug use', input.drugUse);
    demo('fever', 'Fever', input.fever);

    for (final option in investigationOptions) {
      final r = input.investigations[option.key] ?? InvestigationResult.notDone;
      var w = investigationWeights[option.key]?[r];
      if (option.key == 'video_eeg' && r == InvestigationResult.normal && scalpException != null) {
        w = EvidenceWeight({EventCategory.pnes: 0.6, EventCategory.epileptic: -0.3}, scalpException,
            grade: EvidenceGrade.b, source: 'tinuper2016');
      }
      if (w != null) items.add(('${option.label}: ${option.labelFor(r)}', w));
    }

    // ---- damping within correlated groups -------------------------------
    double strength(EvidenceWeight w) => w.weights.values.fold<double>(0, (a, b) => math.max(a, b.abs()));
    final factor = <int, double>{};
    final byGroup = <String, List<int>>{};
    for (var i = 0; i < items.length; i++) {
      final g = items[i].$2.group;
      if (g == null) {
        factor[i] = 1;
      } else {
        byGroup.putIfAbsent(g, () => []).add(i);
      }
    }
    for (final idx in byGroup.values) {
      idx.sort((a, b) => strength(items[b].$2).compareTo(strength(items[a].$2)));
      for (var k = 0; k < idx.length; k++) {
        factor[idx[k]] = k == 0 ? 1 : _dampFactor;
      }
    }

    // ---- apply ------------------------------------------------------------
    final contributions = <Contribution>[];
    final supporting = {for (final c in EventCategory.values) c: <String>[]};
    final against = {for (final c in EventCategory.values) c: <String>[]};
    for (var i = 0; i < items.length; i++) {
      final (label, w) = items[i];
      final f = factor[i]!;
      final deltas = <EventCategory, double>{};
      w.weights.forEach((c, v) {
        deltas[c] = v * f;
        logit[c] = logit[c]! + v * f * _temper;
        if (v * f > 0.25) supporting[c]!.add(w.rationale);
        if (v * f < -0.25) against[c]!.add(w.rationale);
      });
      contributions.add(Contribution(
        label: label,
        rationale: w.rationale,
        deltas: deltas,
        grade: w.grade,
        source: w.source,
        damped: f < 1,
      ));
    }
    contributions.sort((a, b) => _maxAbs(b).compareTo(_maxAbs(a)));

    final raw = _softmax(logit);
    final probabilities = {
      for (final c in EventCategory.values) c: (1 - _mix) * raw[c]! + _mix / EventCategory.values.length,
    };
    for (final c in EventCategory.values) {
      supporting[c] = supporting[c]!.toSet().take(6).toList();
      against[c] = against[c]!.toSet().take(6).toList();
    }

    final localization = _scoreLocalization(input, findings);
    final redFlags = _redFlags(input);
    final calgary = calgaryScore(input);
    final lateralization = _lateralize(input);

    return AssessmentResult(
      probabilities: probabilities,
      priors: priors,
      setting: input.setting,
      supportingFindings: supporting,
      againstFindings: against,
      contributions: contributions,
      localizationScores: localization.$1,
      localizationRationale: localization.$2,
      suggestedInvestigations: _suggest(input, probabilities, redFlags),
      redFlags: redFlags,
      calgary: calgary,
      lateralization: lateralization,
      localizationSuppressed: probabilities[EventCategory.epileptic]! < localizationFloor,
      patternNotes: [
        ..._patterns(input),
        if (scalpException != null && input.investigations['video_eeg'] == InvestigationResult.normal)
          'Conflict: video-EEG showed no ictal change, but this presentation often has none on scalp EEG. '
              'The result does not treat the negative recording as proof of PNES.',
      ],
    );
  }

  static double _maxAbs(Contribution c) => c.deltas.values.fold<double>(0, (a, b) => math.max(a, b.abs()));

  static Map<EventCategory, double> _softmax(Map<EventCategory, double> logit) {
    final m = logit.values.reduce(math.max);
    final exp = {for (final e in logit.entries) e.key: math.exp(e.value - m)};
    final total = exp.values.fold<double>(0, (a, b) => a + b);
    return {for (final e in exp.entries) e.key: e.value / total};
  }

  // ---- Calgary Syncope–Seizure Score ---------------------------------------

  /// Sheldon et al., JACC 2002. A score ≥ 1 favours seizure over syncope
  /// (sensitivity 94%, specificity 94% in the derivation cohort). It was not
  /// derived to separate PNES.
  static CalgaryScore calgaryScore(AssessmentInput i) {
    final items = <MapEntry<String, int>>[];
    void add(bool cond, String label, int pts) {
      if (cond) items.add(MapEntry(label, pts));
    }

    add(i.tongueBite != TongueBiteLocation.none, 'Tongue cut after the spell', 2);
    add(i.has('deja_vu') || i.has('jamais_vu'), 'Déjà vu or jamais vu before', 1);
    add(i.has('emotional_trigger'), 'Emotional stress with the loss of consciousness', 1);
    add(i.has('head_deviation') || i.lateralSigns.containsKey('forced_version'), 'Head turning during the spell', 2);
    add(
      const ['behavioral_arrest', 'tonic_phase', 'clonic_phase', 'myoclonic_jerks', 'memory_loss', 'fencing_posture',
        'figure_of_four', 'automatisms', 'hypermotor_activity'].any(i.has) ||
          i.lateralSigns.containsKey('figure4_extended') || i.lateralSigns.containsKey('unilateral_clonic'),
      'Unresponsive, unusual posturing, jerking limbs or no memory',
      1,
    );
    add(i.has('confusion'), 'Confused after the spell', 1);
    add(i.has('presyncope_lightheaded'), 'Light-headed spells', -2);
    add(i.has('presyncope_sweating'), 'Sweating before the spell', -2);
    add(i.has('prolonged_standing'), 'Prolonged sitting or standing before the spell', -2);

    final score = items.fold<int>(0, (a, e) => a + e.value);
    return CalgaryScore(score: score, items: items, answered: items.isNotEmpty);
  }

  // ---- Red flags -----------------------------------------------------------

  // Why each flag matters (ESC 2018 syncope guideline high-risk features for
  // the cardiac flags) and what to do next.
  static const _cardiacSteps = [
    '12-lead ECG and continuous cardiac monitoring',
    'Consider echocardiography',
    'Consider admission before calling the event seizure or PNES',
  ];

  static const _cardiacWhy = {
    'exertional_onset': 'Loss of consciousness during exertion is a major high-risk feature for structural or arrhythmic heart disease.',
    'supine_onset': 'Reflex syncope rarely starts lying down; onset while supine points to an arrhythmia.',
    'palpitations': 'Sudden palpitations just before the collapse suggest a tachyarrhythmia.',
    'chest_pain': 'New chest pain or breathlessness raises ischaemia, pulmonary embolism or aortic dissection.',
    'fhx_sudden_death': 'Suggests an inherited arrhythmia syndrome or cardiomyopathy (long QT, Brugada, HCM).',
    'structural_heart': 'Severe structural or coronary heart disease or heart failure is a major high-risk feature.',
    'injury_no_prodrome': 'Abrupt loss of consciousness with no warning, causing injury, fits arrhythmic syncope.',
  };

  static const _neuro = {
    'persistent_deficit': (
      'Todd’s paresis fades within hours; a deficit that persists can be a stroke or haemorrhage that presented with a seizure.',
      ['Urgent CT and CT angiography', 'Do not call it Todd’s paresis until stroke and haemorrhage are excluded'],
    ),
    'thunderclap': (
      'A sudden severe headache with the event suggests subarachnoid haemorrhage, RCVS or cerebral venous thrombosis.',
      ['Urgent CT', 'Then CTA/CTV, or LP if CT is normal, as indicated'],
    ),
    'fever_meningism': (
      'Seizure with fever and neck stiffness or rash may be meningitis or encephalitis; delay worsens outcome.',
      ['Blood cultures', 'Empirical antimicrobials and aciclovir without delay', 'LP when safe'],
    ),
    'head_injury': (
      'Intracranial bleeding can cause the seizure or follow the fall; anticoagulation raises the risk.',
      ['CT head', 'Check and reverse anticoagulation if bleeding is found'],
    ),
    'pregnancy': (
      'A seizure in late pregnancy or within 6 weeks postpartum is eclampsia until proven otherwise; venous thrombosis risk is also raised.',
      ['Blood pressure and urine protein', 'Magnesium sulfate if eclampsia is likely', 'Consider CT/MR venography'],
    ),
    'not_back_to_baseline': (
      'Failure to recover within about 30 minutes suggests ongoing non-convulsive seizures or another cause.',
      ['Urgent EEG for non-convulsive status epilepticus', 'Look for stroke, toxins and metabolic encephalopathy'],
    ),
  };

  static List<RedFlag> _redFlags(AssessmentInput i) {
    final flags = <RedFlag>[];
    for (final o in cardiacFlagOptions) {
      if (i.redFlags.contains(o.key)) flags.add(RedFlag(o.label, _cardiacWhy[o.key]!, _cardiacSteps));
    }
    if (i.investigations['ecg'] == InvestigationResult.abnormal) {
      flags.add(const RedFlag(
        'Abnormal ECG',
        'An ECG consistent with arrhythmic syncope is a major high-risk feature.',
        ['Look for long or short QT, Brugada pattern, pre-excitation, high-grade AV block or ischaemia',
         'Cardiology review and monitoring'],
      ));
    }
    for (final o in neuroFlagOptions) {
      if (i.redFlags.contains(o.key)) {
        final (why, steps) = _neuro[o.key]!;
        flags.add(RedFlag(o.label, why, steps, cardiac: false));
      }
    }
    if (i.investigations['glucose'] == InvestigationResult.abnormal) {
      flags.add(const RedFlag(
        'Abnormal glucose',
        'Hypo- or hyperglycaemia can cause both seizures and transient loss of consciousness.',
        ['Correct glucose', 'Reassess before interpreting the event'],
        cardiac: false,
      ));
    }
    return flags;
  }

  // ---- Lateralization ------------------------------------------------------

  static LateralizationResult _lateralize(AssessmentInput i) {
    // Positive log-odds = left hemisphere.
    final left = <(String, double)>[];
    final right = <(String, double)>[];
    double llr(double ppv) => math.log(ppv / (1 - ppv));

    for (final sign in lateralizingSigns) {
      final seen = i.lateralSigns[sign.key];
      if (seen == null) continue;
      final hemi = sign.contralateral ? seen.opposite : seen;
      final text = '${sign.label} (${seen.label.toLowerCase()}) → ${hemi.label.toLowerCase()} hemisphere, ~${(sign.ppv * 100).round()}%';
      (hemi == Side.left ? left : right).add((text, llr(sign.ppv)));
    }
    if (i.has('aphasia')) left.add(('Postictal aphasia → dominant (usually left) hemisphere', llr(0.9)));
    if (i.has('ictal_speech_preserved')) {
      right.add(('Intelligible ictal speech → non-dominant (usually right) hemisphere', llr(0.83)));
    }
    if (i.has('ictal_vomiting')) right.add(('Ictal vomiting or spitting → non-dominant (usually right) temporal', llr(0.8)));

    double damped(List<(String, double)> xs) {
      final v = xs.map((e) => e.$2).toList()..sort((a, b) => b.compareTo(a));
      var t = 0.0;
      for (var k = 0; k < v.length; k++) {
        t += k == 0 ? v[k] : v[k] * _dampFactor;
      }
      return t;
    }

    if (left.isEmpty && right.isEmpty) {
      return const LateralizationResult(side: null, probability: 0.5, forLeft: [], forRight: [], conflict: false);
    }
    final l = damped(left) - damped(right);
    final pLeft = 1 / (1 + math.exp(-l));
    final side = l.abs() < 0.05 ? null : (l > 0 ? Side.left : Side.right);
    return LateralizationResult(
      side: side,
      probability: side == Side.right ? 1 - pLeft : pLeft,
      forLeft: left.map((e) => e.$1).toList(),
      forRight: right.map((e) => e.$1).toList(),
      conflict: left.isNotEmpty && right.isNotEmpty,
    );
  }

  // ---- Named patterns ------------------------------------------------------

  static List<String> _patterns(AssessmentInput i) {
    final notes = <String>[];
    if (i.has('gelastic_laughter')) {
      notes.add('Gelastic seizures: look first for a hypothalamic hamartoma (MRI with thin hypothalamic cuts); '
          'frontal and temporal origins also occur.');
    }
    if (i.has('dacrystic_crying')) {
      notes.add('Dacrystic seizures are rare (hypothalamic hamartoma or temporal onset). Ordinary tearful crying '
          'during an event favours PNES instead.');
    }
    if (i.has('fencing_posture') || i.has('figure_of_four')) {
      notes.add('Asymmetric tonic posturing points to the supplementary motor area or spread to it; the extended '
          'arm is usually contralateral to onset.');
    }
    if (i.has('laryngeal_constriction') && (i.has('hypermotor_activity') || i.has('somatosensory') || i.has('gustatory'))) {
      notes.add('Throat constriction or perioral tingling with hypermotor or sensory features: consider '
          'insulo-opercular epilepsy, which mimics frontal and temporal seizures.');
    }
    if (i.has('epigastric_rising') && (i.has('lip_smacking') || i.has('hand_automatisms') || i.has('automatisms'))) {
      notes.add('Epigastric aura followed by oroalimentary or manual automatisms is the classic mesial temporal sequence.');
    }
    final presyncope = i.has('presyncope_lightheaded') || i.has('presyncope_sweating') || i.has('prolonged_standing');
    if (i.has('myoclonic_jerks') && (presyncope || i.duration == SeizureDuration.brief)) {
      notes.add('Brief arrhythmic jerks after a presyncopal prodrome or lasting seconds is convulsive syncope: '
          'jerks occur in about 90% of video-recorded syncope.');
    }
    final focalClue = i.auraFindings.isNotEmpty || i.lateralSigns.isNotEmpty ||
        i.semiologyFindings.any((k) => localizationWeights.containsKey(k) &&
            !(localizationWeights[k]!.keys.length == 1 && localizationWeights[k]!.containsKey(LocalizationRegion.generalized)));
    if ((i.has('tonic_phase') || i.has('clonic_phase')) && !focalClue) {
      notes.add('Bilateral tonic–clonic movements alone do not show where the seizure began: focal-to-bilateral and '
          'generalized onset look the same. Onset stays unknown until an aura, early focal signs or the EEG decide it.');
    }
    if (i.duration == SeizureDuration.prolonged && (i.has('tonic_phase') || i.has('clonic_phase'))) {
      notes.add('Convulsing for 5 minutes or more is status epilepticus until proven otherwise: give a benzodiazepine '
          'without waiting for the diagnosis. Duration alone never establishes PNES.');
    }
    final age = i.ageYears;
    if (age != null && age >= 60) {
      notes.add('First event after 60: arrhythmia, TIA and acute symptomatic seizures (stroke, metabolic, drugs) '
          'are more common, and new-onset epilepsy is often vascular. Age does not change the numbers above.');
    }
    if (age != null && age < 20 && i.has('behavioral_arrest') && i.duration == SeizureDuration.brief &&
        !i.has('tonic_phase') && !i.has('clonic_phase')) {
      notes.add('Brief staring spells in a child or adolescent: consider absence seizures; hyperventilation during '
          'the EEG often provokes them.');
    }
    if (i.has('hypermotor_activity') && i.has('from_sleep')) {
      notes.add('Hypermotor events from sleep: sleep-related hypermotor epilepsy is the main alternative to a '
          'parasomnia or PNES; a home video of a typical event helps most.');
    }
    return notes;
  }

  // ---- Localization --------------------------------------------------------

  (List<MapEntry<LocalizationRegion, double>>, List<String>) _scoreLocalization(
      AssessmentInput input, Set<String> findings) {
    final raw = {for (final r in LocalizationRegion.values) r: 1.0};
    final rationale = <String>[];
    // Brief arrest with instant recovery and no aura or automatisms is the
    // absence pattern, not a temporal one.
    final absence = findings.contains('behavioral_arrest') &&
        input.duration == SeizureDuration.brief &&
        findings.contains('immediate_recovery') &&
        input.auraFindings.isEmpty &&
        !findings.any(const {'automatisms', 'lip_smacking', 'hand_automatisms', 'confusion'}.contains);
    if (absence) {
      raw[LocalizationRegion.generalized] = raw[LocalizationRegion.generalized]! + 3.0;
      rationale.add('Brief arrest with instant recovery (absence pattern)');
    }
    for (final key in findings) {
      final w = localizationWeights[key];
      if (w == null) continue;
      w.forEach((r, v) => raw[r] = raw[r]! + v);
      rationale.add(findingLabels[key] ?? key);
    }
    final total = raw.values.fold<double>(0, (a, b) => a + b);
    final entries = raw.entries.map((e) => MapEntry(e.key, e.value / total)).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return (entries, rationale.take(6).toList());
  }

  // ---- Next steps ----------------------------------------------------------

  static List<String> _suggest(AssessmentInput i, Map<EventCategory, double> p, List<RedFlag> flags) {
    final s = <String>[];
    bool notDone(String k) => i.investigations[k] == InvestigationResult.notDone;
    final sorted = p.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final top = sorted[0].key;
    final second = sorted[1].key;
    final close = sorted[0].value - sorted[1].value < 0.15;
    bool inTop2(EventCategory c) => top == c || second == c;

    if (notDone('ecg')) {
      s.add('12-lead ECG — required after any transient loss of consciousness (QTc, Brugada, pre-excitation, conduction block).');
    }
    if (notDone('glucose')) s.add('Capillary blood glucose.');
    if (flags.any((f) => f.cardiac)) {
      s.add('Cardiac monitoring and cardiology review because of the red flags above.');
    }
    if (inTop2(EventCategory.epileptic)) {
      if (notDone('eeg')) s.add('Routine EEG, ideally within 24–48 h; sleep-deprived EEG if it is normal.');
      if (i.investigations['eeg'] == InvestigationResult.normal) {
        s.add('A normal routine EEG does not exclude epilepsy: repeat with sleep deprivation or prolonged recording.');
      }
      if (notDone('mri')) s.add('MRI brain with an epilepsy protocol.');
    }
    if (inTop2(EventCategory.pnes) || (close && inTop2(EventCategory.epileptic))) {
      if (notDone('video_eeg')) {
        s.add('Video-EEG capture of a typical event: the standard for a documented PNES diagnosis.');
      }
      s.add('Ask a witness for a smartphone video of the next typical event.');
    }
    if (inTop2(EventCategory.syncope)) {
      s.add('Lying and standing blood pressure; consider tilt testing or ambulatory ECG if events recur.');
    }
    if (notDone('prolactin') && inTop2(EventCategory.epileptic) && inTop2(EventCategory.pnes)) {
      s.add('Prolactin 10–20 min after any future event (helps seizure vs PNES, not seizure vs syncope).');
    }
    if (top == EventCategory.epileptic) {
      s.add('Neurology or first-seizure clinic review; advise on driving and safety.');
    } else if (top == EventCategory.pnes) {
      s.add('Explain the diagnosis positively and refer to a PNES pathway with psychological therapy once confirmed.');
    }
    return s.toSet().toList();
  }
}
