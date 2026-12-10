"""Known metric signals: measured grid, the beat model's bars, independent confirmation.

The beat model (Beat This! + DBN) proposes the pulse and the bars. Its own
accuracy is measured by the P12-a comparison and by `test_dj_beat_grid` on
real model output; here its events are given exactly, on its 20 ms frames,
so each guarantee downstream is checked against a known answer — including
model events that are wrong.
"""
import numpy as np
import pytest

from shared.main.dj.analysis import _compose

RATE = 11025
MODEL_FPS = 50


def metric_signal(*, beats_per_bar=4, subdivision=2, period=.5, seconds=72., first=.25,
                  pickup=0, weak_first=False, syncopated=False, change=None, drift=0., rate=RATE):
    rng = np.random.default_rng(1804)
    samples = np.zeros(round(seconds * rate), dtype=np.float32)
    beats, bars = [], []

    def add(at, sound, gain):
        start = round(at * rate)
        end = min(len(samples), start + len(sound))
        if start >= 0 and end > start:
            samples[start:end] += gain * sound[:end-start]

    t = np.arange(round(.15 * rate)) / rate
    kick = np.sin(2 * np.pi * (65 * t + 3 * (1 - np.exp(-t / .02)))) * np.exp(-t / .04)
    kick[:round(.002 * rate)] += rng.normal(0, .3, round(.002 * rate))
    hat_t = np.arange(round(.035 * rate)) / rate
    hat = rng.normal(0, 1, len(hat_t)) * np.exp(-hat_t / .006)
    at, index, bar = first, 0, 0
    while at < seconds - .4:
        size = beats_per_bar if change is None or at < change[0] else change[1]
        position = (index - pickup) % size
        local_period = period * (1 + drift * np.sin(at / 6))
        beats.append(at)
        add(at, kick, .7 if position == 0 and weak_first else 1. if position == 0 else .7)
        if subdivision:
            for fraction in range(1, subdivision):
                add(at + local_period * fraction / subdivision, hat, .15)
        if syncopated:
            add(at + local_period / 2, hat, .4)
        if position == 0:
            bars.append(at)
            chord = ((0, 4, 7), (5, 9, 0), (7, 11, 2), (9, 0, 4))[bar % 4]
            chord_t = np.arange(round(local_period * size * rate)) / rate
            sound = sum(np.sin(2*np.pi*220*2**(pitch/12)*chord_t) for pitch in chord)
            sound *= np.minimum(chord_t / .015, 1) * np.minimum((chord_t[-1] - chord_t) / .015, 1)
            add(at, sound, .08)
            bar += 1
        at += local_period
        index += 1
    samples += rng.normal(0, .0001, len(samples))
    return samples, np.array(beats), np.array(bars)


def model_events(beats, bars):
    """The beat model's report of known beats and first beats: whole 20 ms frames."""
    frames = lambda times: np.round(np.asarray(times) * MODEL_FPS) / MODEL_FPS  # noqa: E731
    return frames(beats), frames(bars)


def analyse_signal(model=model_events, **kwargs):
    samples, beats, bars = metric_signal(**kwargs)
    events = model(beats, bars)
    analysis = _compose(samples, samples, RATE, duration=len(samples)/RATE, tail_start=0, events=(events, events))
    return analysis, beats, bars


def confirmed(region):
    return region['metre_confidence'] > 0 and region['downbeat_confidence'] > 0


@pytest.mark.parametrize('size,subdivision', [(3, 2), (4, 2), (2, 3)])
@pytest.mark.parametrize('first,pickup,weak', [(.25, 0, False), (.83, 1, True)])
def test_right_model_bars_are_confirmed_by_independent_evidence(size, subdivision, first, pickup, weak):
    analysis, beats, bars = analyse_signal(beats_per_bar=size, subdivision=subdivision,
                                           first=first, pickup=pickup, weak_first=weak)
    assert analysis['bpm'] == pytest.approx(120, abs=.03)
    grid = np.array(analysis['beat_grid'])
    assert max(min(abs(grid - t)) for t in beats[2:-2]) < .003
    regions = analysis['metric_regions']
    known = [row for row in regions if row['beats_per_bar'] is not None]
    assert known and all(row['beats_per_bar'] == size for row in known), regions
    assert all(row['subdivision'] == subdivision for row in known), regions
    detected = np.array(analysis['downbeats'])
    assert np.mean([min(abs(bars - t)) < .01 for t in detected[1:-1]]) > .95
    # Model and harmony/accent profile agree: the first beat is confirmed.
    agreed = sum(row['end'] - row['start'] for row in known if confirmed(row))
    assert agreed / analysis['duration'] > .8, regions


@pytest.mark.parametrize('size', [3, 4])
@pytest.mark.parametrize('error', ['phase', 'grouping'])
def test_wrong_model_bars_are_reported_but_never_confirmed(size, error):
    def wrong(beats, bars):
        times, _ = model_events(beats, bars)
        if error == 'phase':  # The whole bar shifted by one beat, as the network does.
            return times, times[1::size]
        return times, times[::7 - size]  # Four-beat bars on 3/4 music and vice versa.

    analysis, _, _ = analyse_signal(model=wrong, beats_per_bar=size)
    assert analysis['bpm'] == pytest.approx(120, abs=.03)
    regions = analysis['metric_regions']
    assert any(row['beats_per_bar'] for row in regions)  # The estimate stays visible.
    assert not any(confirmed(row) for row in regions), regions
    assert analysis['metre_confidence'] == analysis['downbeat_confidence'] == 0


def test_uniform_pulses_never_confirm_a_bar_or_a_subdivision():
    samples = np.zeros(72 * RATE, dtype=np.float32)
    times = np.arange(round(.1 * RATE)) / RATE
    hit = np.sin(2 * np.pi * 80 * times) * np.exp(-times / .025)
    beats = np.arange(.25, 71, .5)
    for at in beats:
        start = round(at * RATE)
        samples[start:start + len(hit)] += hit
    # The networks measured in P12-a all invent first beats on a uniform pulse.
    invented = model_events(beats, beats[::4])
    analysis = _compose(samples, samples, RATE, duration=72, tail_start=0, events=(invented, invented))
    assert analysis['tempo_confidence'] > .9
    assert analysis['metre_confidence'] == 0
    assert analysis['downbeat_confidence'] == 0
    assert all(row['subdivision'] is None for row in analysis['metric_regions'])
    # Without first beats from the model there is no bar at all, not a 4/4 default.
    silent = model_events(beats, [])
    analysis = _compose(samples, samples, RATE, duration=72, tail_start=0, events=(silent, silent))
    assert analysis['bar_seconds'] is None
    assert analysis['beats_per_bar'] is None
    assert analysis['downbeats'] == []


def test_changes_are_local_and_not_interpolated_across_long_track_windows():
    analysis, _, _ = analyse_signal(change=(36.25, 3))
    regions = analysis['metric_regions']
    # The block holding the change has no single bar length and abstains.
    assert [row['beats_per_bar'] for row in regions if row['beats_per_bar']] == [4, 3]
    assert all(row['end'] <= 36.26 for row in regions if row['beats_per_bar'] == 4)
    assert all(row['start'] >= 36.24 for row in regions if row['beats_per_bar'] == 3)
    assert analysis['bar_seconds'] is None
    # Independent head/tail windows cannot manufacture bars in the middle.
    samples, beats, bars = metric_signal(seconds=72)
    events = model_events(beats, bars)
    long = _compose(samples, samples.copy(), RATE, duration=600, tail_start=528, events=(events, events))
    assert all(row['end'] <= 72 or row['start'] >= 528 for row in long['metric_regions'])
    assert not any(72 < t < 528 for t in long['downbeats'])
    assert not any(72 < t < 528 for t in long['beat_grid'])
    assert not any(s['start'] < 72 and s['end'] > 72 for s in long['sections'])


@pytest.mark.parametrize('options', [{'syncopated': True}, {'drift': .015}, {'subdivision': None}])
def test_syncopation_drift_and_missing_subdivisions_preserve_separate_confidences(options):
    analysis, _, bars = analyse_signal(**options)
    known = [row for row in analysis['metric_regions'] if row['beats_per_bar']]
    assert known and all(row['beats_per_bar'] == 4 for row in known)
    assert all(min(abs(bars - t)) < .015 for t in analysis['downbeats'])
    if options.get('drift'):
        assert analysis['tempo_confidence'] <= .6
    if 'subdivision' in options:
        assert all(row['subdivision'] is None for row in known)


def test_mixed_block_abstains_when_a_change_falls_inside_it():
    analysis, _, bars = analyse_signal(change=(31.25, 3))
    unknown = [row for row in analysis['metric_regions'] if row['beats_per_bar'] is None]
    assert any(row['start'] < 31.25 < row['end'] for row in unknown)
    assert all(min(abs(bars - t)) < .01 for t in analysis['downbeats'])


def test_unpulsed_material_keeps_metre_unknown_even_with_a_clear_key():
    samples = (.2 * np.sin(2 * np.pi * 220 * np.arange(24 * RATE) / RATE)).astype(np.float32)
    for events in (None, (np.array([]), np.array([]))):
        analysis = _compose(samples, samples, RATE, duration=24, tail_start=0,
                            events=None if events is None else (events, events))
        assert analysis['bpm'] == 0
        assert analysis['metric_regions'] == []
        assert analysis['bar_seconds'] is None
        assert analysis['downbeats'] == []


def test_measured_binary_and_ternary_attacks_can_leave_subdivision_ambiguous():
    analysis, _, _ = analyse_signal(beats_per_bar=2, subdivision=3, syncopated=True)
    assert analysis['metric_regions']
    assert all(row['beats_per_bar'] == 2 for row in analysis['metric_regions'])
    assert all(row['subdivision'] is None for row in analysis['metric_regions'])
    assert all(row['pulse_unit'] is None for row in analysis['metric_regions'])


def metric_analysis(*, size=4, period=.5, subdivision=2, duration=240, offset=.25, coverage_start=0.,
                    confirmed=True, pulse_confidence=1., head=0., tail=None, one=0):
    """Exact measured contract; independent of the detector's success on music.

    `head`/`tail`: seconds at the start, and from `tail` on, where the same
    pulse holds but the model measures no one. `one`: the grid beat of the
    first one, counted in whole bars.
    """
    from test_dj_sections import measured
    analysis = measured(bpm=60 / period, duration=duration, offset=offset)
    bars = analysis['beat_grid'][one::size]
    end = duration if tail is None else tail
    ones = [t for t in bars if head <= t < end]
    analysis.update(downbeats=ones, phrases=[{'start': t, 'bars': 8, 'evidence': 'counted'} for t in ones[::8]], bar_seconds=period * size,
                    outro_cue=bars[-min(len(bars), 17)])
    evidence = 1. if confirmed else 0.
    region = {
        'start': max(coverage_start, head), 'end': end, 'period': period, 'pulse_unit': 'dotted_quarter' if subdivision == 3 else 'quarter',
        'beats_per_bar': size, 'subdivision': subdivision, 'bar_seconds': period * size,
        'pulse_confidence': pulse_confidence, 'metre_confidence': evidence, 'downbeat_confidence': evidence,
        'subdivision_confidence': 1., 'downbeats': ones,
    }
    unbarred = {'beats_per_bar': None, 'bar_seconds': None, 'metre_confidence': 0., 'downbeat_confidence': 0., 'downbeats': []}
    analysis['metric_regions'] = ([{**region, **unbarred, 'start': coverage_start, 'end': head}] if head > coverage_start else []) + [region] + (
        [{**region, **unbarred, 'start': tail, 'end': duration}] if tail is not None else [])
    if pulse_confidence <= .6:
        analysis['tempo_confidence'] = pulse_confidence
    return analysis


@pytest.mark.parametrize('left,right,alignment', [
    (metric_analysis(size=3), metric_analysis(), 'beats'),
    (metric_analysis(size=3), metric_analysis(size=3, period=.48), 'bars'),
    (metric_analysis(size=4), metric_analysis(size=2, period=1.), 'bars'),
    (metric_analysis(size=2, subdivision=3), metric_analysis(size=2, subdivision=3), 'bars'),
    (metric_analysis(confirmed=False), metric_analysis(confirmed=False), 'beats'),
])
def test_pair_promises_only_the_alignment_it_can_execute(left, right, alignment):
    from shared.main.listening.dj_engine import plan_transition
    from shared.main.dj.timing import BEATMATCH_TECHNIQUES, rate_fits
    plan = plan_transition(left, right)
    assert plan['technique'] in BEATMATCH_TECHNIQUES
    assert plan['sync']['alignment'] == alignment
    assert rate_fits(plan)
    assert plan['score'] > 0
    sync = plan['sync']
    if sync['out_bar_seconds'] is not None:
        # Equal executed bars: confirmed for `bars`, the model's estimate for `beats`.
        assert sync['in_bar_seconds'] / plan['playback_rate'] == pytest.approx(sync['out_bar_seconds'], abs=.000005)
        assert plan['overlap_bars'] == pytest.approx(plan['overlap_seconds'] / sync['out_bar_seconds'], abs=.001)
    else:
        # Three against four pulses at one period: the pulse is shared, the bars are not.
        assert alignment == 'beats' and sync['in_bar_seconds'] is None and plan['overlap_bars'] is None


@pytest.mark.parametrize('side', [0, 1])
@pytest.mark.parametrize('change', ['unknown', 'end', 'drift', 'gap', 'local-period', 'unsteady'])
def test_full_overlap_must_have_consistent_evidence(side, change):
    from shared.main.listening.dj_engine import plan_transition
    from shared.main.dj.timing import BEATMATCH_TECHNIQUES
    pair = [metric_analysis(), metric_analysis()]
    analysis = pair[side]
    if change == 'unknown':
        analysis['metric_regions'] = []
    elif change == 'end':
        analysis['metric_regions'][0]['end'] = 12
    elif change == 'drift':
        analysis['beat_grid'] = [t + (.01 if 4 < t < 230 else 0) for t in analysis['beat_grid']]
    elif change == 'gap':
        analysis['beat_grid'] = [t for t in analysis['beat_grid'] if not (4 < t < 12 or 200 < t < 210)]
    elif change == 'unsteady':
        pair[side] = metric_analysis(pulse_confidence=.6)
    else:
        different = metric_analysis(period=.55)
        analysis.update(beat_grid=different['beat_grid'], downbeats=different['downbeats'])
    plan = plan_transition(*pair)
    assert plan['technique'] not in BEATMATCH_TECHNIQUES
    assert plan['sync']['alignment'] == 'none'
    assert plan['score'] == 0


def test_metric_pair_cannot_be_promoted_by_key_or_composite_confidence():
    from shared.main.listening.dj_engine import plan_transition
    left = metric_analysis(size=3)
    right = metric_analysis()
    left.update(key='C', mode='major', confidence=1., tempo_confidence=1.)
    right.update(key='C', mode='major', confidence=1., tempo_confidence=1.)
    plan = plan_transition(left, right)
    assert plan['sync']['alignment'] == 'beats'
    assert plan['sync']['out_bar_seconds'] is None and plan['sync']['in_bar_seconds'] is None


def test_metric_fallback_claims_no_alignment():
    from shared.main.dj.contracts import fallback_analysis
    from shared.main.listening.dj_engine import plan_transition
    cold = plan_transition(fallback_analysis(), metric_analysis())
    assert cold['sync']['alignment'] == 'none'
    assert cold['sync']['out_bar_seconds'] is None
    assert cold['overlap_bars'] is None


def test_routes_requests_placement_repair_and_pool_share_metric_admission():
    from shared.main.listening.dj_engine import order_continuous_route, order_route, route_to_request
    from shared.main.dj.routes import choose_placement, choose_request_segment, repair_route
    from shared.main.listening.dj_pool import add_measured_bridges
    from shared.main.dj.timing import beatmatch_fits
    seed = metric_analysis()
    matching = ({'id': 'matching'}, metric_analysis())
    unsteady = ({'id': 'unsteady'}, metric_analysis(pulse_confidence=.6))
    candidates = [unsteady, matching]
    for order in (order_continuous_route(seed, candidates), order_route(seed, candidates, limit=2)):
        assert order[0]['id'] == 'matching'
        assert beatmatch_fits(order[0]['transition'], seed, matching[1])
        assert order[-1]['transition']['sync']['alignment'] == 'none'
    # A clean first leg cannot conceal an incompatible final leg via an average.
    assert [row['id'] for row in route_to_request(seed, [matching], unsteady)] == ['unsteady']
    segment, _ = choose_request_segment(seed, [matching], [unsteady], max_starts=3)
    assert [row['id'] for row in segment] == ['unsteady']
    _, segment, _ = choose_placement(seed, [], unsteady, [matching])
    assert [row['id'] for row in segment] == ['unsteady']
    repaired = repair_route(seed, [(True, dict(unsteady[0], route_kind='user'), unsteady[1])], [matching], target=1)
    assert [row['id'] for row in repaired] == ['unsteady']
    route = [{'id': 'unsteady', 'analysis': unsteady[1]}]
    assert [row['id'] for row in add_measured_bridges(seed, route, [matching])] == ['unsteady']


def test_a_metric_bridge_is_admitted_when_both_executed_legs_fit():
    from shared.main.listening.dj_engine import route_to_request
    from shared.main.dj.timing import beatmatch_fits
    seed = metric_analysis(period=.6)
    bridge = ({'id': 'bridge'}, metric_analysis(period=60 / 105))
    target = ({'id': 'target'}, metric_analysis(period=60 / 110))
    route = route_to_request(seed, [bridge], target)
    assert [row['id'] for row in route] == ['bridge', 'target']
    assert beatmatch_fits(route[0]['transition'], seed, bridge[1])
    assert beatmatch_fits(route[1]['transition'], bridge[1], target[1])


def test_shared_metric_vectors_are_the_actual_server_plans():
    import json
    from pathlib import Path
    from shared.main.listening.dj_engine import plan_transition
    from shared.main.dj.timing import rate_mode
    cases = json.loads((Path(__file__).resolve().parents[1] / 'shared/contracts/dj_metric_plans.json').read_text())
    assert {case['transition']['sync']['alignment'] for case in cases} == {'bars', 'beats'}
    assert any(case.get('split') for case in cases)
    for case in cases:
        # `split`: planned for players that move both decks to a shared tempo.
        with rate_mode('split' if case.get('split') else None):
            assert plan_transition(metric_analysis(**case['outgoing']), metric_analysis(**case['incoming'])) == case['transition'], case['name']


def test_missing_head_or_middle_cannot_borrow_a_remote_downbeat_or_echo_pulse():
    from shared.main.listening.dj_engine import plan_transition
    tail_only = metric_analysis(duration=600, coverage_start=528)
    tail_only['beat_grid'] = [t for t in tail_only['beat_grid'] if t >= 528]
    tail_only['downbeats'] = [t for t in tail_only['downbeats'] if t >= 528]
    tail_only['metric_regions'][0]['downbeats'] = tail_only['downbeats']
    tail_only['intro_cue'] = 0.
    incoming = plan_transition(metric_analysis(duration=600), tail_only)
    assert incoming['in_cue'] == 0  # Never seek to the only known bar at 528 s.
    assert incoming['sync']['alignment'] == 'none'
    tail_only['outro_cue'] = 300.
    outgoing = plan_transition(tail_only, metric_analysis(duration=600))
    assert outgoing['out_cue'] == 300
    assert outgoing['technique'] == 'structural_fade'
    assert 'echo_delay_seconds' not in outgoing


@pytest.mark.parametrize('out_options,in_options,alignment,cycle', [
    ({'confirmed': False}, {'confirmed': False, 'size': 3}, 'beats', [1, 1]),  # Four against three pulses.
    ({'confirmed': False, 'size': 3}, {'confirmed': False}, 'beats', [1, 1]),
    ({'confirmed': False}, {'confirmed': False, 'period': 1 / 3}, 'beats', [2, 3]),  # 120 -> 180 BPM.
    ({'confirmed': False, 'period': 60 / 180}, {'confirmed': False}, 'beats', [3, 2]),  # 180 -> 120 BPM.
    ({'confirmed': False, 'period': 60 / 116}, {'confirmed': False, 'period': 60 / 176}, 'beats', [2, 3]),
    ({'confirmed': False, 'period': 60 / 90}, {'confirmed': False}, 'beats', [3, 4]),  # 90 -> 120 BPM.
    ({'size': 3}, {'size': 2, 'period': .75}, 'bars', [3, 2]),  # Equal 1.5 s bars from 3:2 pulses.
    ({'size': 2, 'subdivision': 3, 'period': .75}, {'size': 4, 'period': .5}, 'beats', [2, 3]),
])
def test_binary_and_ternary_readings_mix_on_their_common_cycle(out_options, in_options, alignment, cycle):
    import math
    from shared.main.listening.dj_engine import plan_transition
    from shared.main.dj.timing import BEATMATCH_TECHNIQUES, beatmatch_fits, rate_fits
    outgoing, incoming = metric_analysis(**out_options), metric_analysis(**in_options)
    plan = plan_transition(outgoing, incoming)
    sync = plan['sync']
    assert plan['technique'] in BEATMATCH_TECHNIQUES and plan['score'] > 0
    assert sync['alignment'] == alignment and sync['cycle_beats'] == cycle
    assert rate_fits(plan) and beatmatch_fits(plan, outgoing, incoming)
    m, n = cycle
    # m outgoing beats last as long as n incoming beats at the executed rate.
    assert m * sync['out_period'] == pytest.approx(n * sync['in_period'] / plan['playback_rate'], rel=1e-5)
    # Moving the cue keeps the outgoing one (whole bars) and the cycle (whole cycles).
    beats = sync['relocation_seconds'] / sync['out_period']
    size = out_options.get('size', 4)
    assert beats == pytest.approx(round(beats), abs=1e-4)
    assert round(beats) == math.lcm(size, m)
    # Both cues sit on a first beat, so the cycle starts on both ones.
    assert plan['out_cue'] in outgoing['downbeats'] and plan['in_cue'] in incoming['downbeats']


def test_no_common_cycle_within_the_speed_limit_is_not_beatmatched():
    from shared.main.listening.dj_engine import plan_transition
    from shared.main.dj.timing import BEATMATCH_TECHNIQUES
    plan = plan_transition(metric_analysis(), metric_analysis(period=60 / 100))  # 120 -> 100 BPM.
    assert plan['technique'] not in BEATMATCH_TECHNIQUES
    assert plan['sync']['alignment'] == 'none' and plan['sync']['cycle_beats'] is None
    assert plan['score'] == 0 and plan['playback_rate'] == 1


def test_relocation_keeps_whole_bars_when_a_later_block_has_no_bar():
    # User's session, 2026-10-26: a block without a regular model bar inside
    # the overlap shrank the relocation step to one beat; the player moved a
    # measured one to a beat 4 and the incoming one landed on it.
    from shared.main.listening.dj_engine import plan_transition
    outgoing = metric_analysis(confirmed=False)
    region = outgoing['metric_regions'][0]
    bars = region['downbeats']
    outgoing['metric_regions'] = [
        {**region, 'end': 210., 'downbeats': [t for t in bars if t < 210]},
        {**region, 'start': 210., 'end': 220., 'beats_per_bar': None, 'bar_seconds': None, 'downbeats': []},
        {**region, 'start': 220., 'downbeats': [t for t in bars if t >= 220]},
    ]
    plan = plan_transition(outgoing, metric_analysis(confirmed=False))
    sync = plan['sync']
    assert plan['out_cue'] == 206.25 and sync['alignment'] == 'beats'
    assert sync['relocation_seconds'] == pytest.approx(2.0)  # Four beats, not one.


def test_overlap_within_the_phase_tolerance_of_coverage_is_admitted():
    from shared.main.listening.dj_engine import plan_transition
    from shared.main.dj.timing import rate_fits
    outgoing = metric_analysis(confirmed=False)
    outgoing['metric_regions'][0]['end'] = 206.25 + 32 - 0.0009  # As measured: 0.9 ms short.
    plan = plan_transition(outgoing, metric_analysis(confirmed=False))
    assert plan['out_cue'] == 206.25 and plan['overlap_seconds'] == 32
    assert plan['sync']['alignment'] == 'beats' and rate_fits(plan)


def test_an_unbarred_intro_counts_its_one_back_from_the_bar_the_beat_reveals():
    # "Teardrops (Rules Remix)", user's session: 12 s of counterpoint without a
    # measured one, then the beat enters one beat later than whole bars from
    # the grid's start. The cue on beat 2 put that one on the outgoing 2.
    from shared.main.listening.dj_engine import plan_transition
    incoming = metric_analysis(head=12., one=3)
    incoming['intro_cue'] = 1.25
    plan = plan_transition(metric_analysis(), incoming)
    assert plan['sync']['alignment'] == 'beats'
    assert plan['in_cue'] == 1.75
    assert round((incoming['downbeats'][0] - plan['in_cue']) / .5) % 4 == 0


@pytest.mark.parametrize('change', ['gap', 'shifted', 'unsteady'])
def test_a_one_is_never_counted_across_a_broken_pulse(change):
    from shared.main.dj.timing import projected_bar
    intact = metric_analysis(head=12., one=3)
    projected = projected_bar(intact, intact['metric_regions'][0])
    assert projected['beats_per_bar'] == 4 and projected['downbeats'][:2] == [1.75, 3.75]
    incoming = metric_analysis(head=12., one=3)
    head = incoming['metric_regions'][0]
    if change == 'gap':
        incoming['beat_grid'] = [t for t in incoming['beat_grid'] if not 6 < t < 8]
    elif change == 'shifted':
        incoming['beat_grid'] = [t + (.1 if t > 8 else 0) for t in incoming['beat_grid']]
    else:
        head['pulse_confidence'] = .6
    assert projected_bar(incoming, head) is None


def test_an_unbarred_tail_keeps_whole_bars_counted_from_the_last_measured_one():
    from shared.main.listening.dj_engine import plan_transition
    outgoing = metric_analysis(size=3, tail=200.)
    plan = plan_transition(outgoing, metric_analysis())
    assert plan['out_cue'] > 200
    assert round((plan['out_cue'] - outgoing['downbeats'][-1]) / .5) % 3 == 0
    # Players relocate by whole counted bars, not single beats.
    assert plan['sync']['relocation_seconds'] == 1.5
