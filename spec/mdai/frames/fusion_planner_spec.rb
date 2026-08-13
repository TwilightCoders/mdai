require 'spec_helper'

RSpec.describe Mdai::Frames::FusionPlanner do
  def curve(pairs)
    Mdai::Frames::DeltaCurve.new(
      pairs.map { |t, score| Mdai::Frames::DeltaCurve::Sample.new(t: t, score: score) }
    )
  end

  # A quiet 100s timeline with two real visual events.
  let(:delta) do
    samples = (0..100).map { |i| [i.to_f, 0.05] }
    samples[30] = [30.0, 2.0]
    samples[70] = [70.0, 1.8]
    curve(samples)
  end

  let(:nominations) { [{ seconds: 10.0, reason: 'as you can see here' }] }

  subject(:planner) { described_class.new(budget: 10, duration_s: 100.0) }

  it 'fuses both signals into one plan' do
    plan = planner.plan(delta_curve: delta, nominations: nominations)
    sources = plan.flat_map(&:sources).uniq
    expect(sources).to include(:transcript, :delta)
    expect(plan.map(&:seconds)).to eq(plan.map(&:seconds).sort)
  end

  it 'carries the transcript reason through as provenance' do
    plan = planner.plan(delta_curve: delta, nominations: nominations)
    cue = plan.find { |c| c.sources.include?(:transcript) }
    expect(cue.reason).to eq('as you can see here')
    expect(cue.provenance).to include('as you can see here')
  end

  it 'snaps a transcript cue off a busy frame onto a settled one' do
    busy = curve([[9.0, 0.1], [10.0, 5.0], [11.0, 0.0], [12.0, 0.1]])
    plan = described_class.new(budget: 4, duration_s: 12.0)
                          .plan(delta_curve: busy, nominations: [{ seconds: 10.0, reason: 'here' }])
    cue = plan.find { |c| c.sources.include?(:transcript) }
    expect(cue.seconds).to eq(11.0)
  end

  it 'merges a moment both signals nominated, combining provenance' do
    plan = planner.plan(delta_curve: delta, nominations: [{ seconds: 30.0, reason: 'this chart' }])
    merged = plan.find { |c| (c.seconds - 30.0).abs <= 1.0 }
    expect(merged.sources).to include(:transcript, :delta)
    expect(merged.provenance).to include('this chart')
    expect(merged.provenance).to match(/visual change/)
  end

  it 'guarantees no stretch goes entirely unseen' do
    plan = described_class.new(budget: 10, duration_s: 100.0)
                          .plan(delta_curve: delta, nominations: [{ seconds: 1.0, reason: 'intro' }])
    times = plan.map(&:seconds)
    max_gap = times.each_cons(2).map { |a, b| b - a }.max || 0
    expect(max_gap).to be <= 31.0 # 3x average spacing for a 10-frame budget
    expect(plan.map(&:sources).flatten).to include(:coverage)
  end

  it 'never exceeds the budget' do
    many = (1..50).map { |i| { seconds: i * 2.0, reason: "cue #{i}" } }
    plan = described_class.new(budget: 6, duration_s: 100.0).plan(delta_curve: delta, nominations: many)
    expect(plan.size).to be <= 6
  end

  it 'prefers doubly-nominated moments when trimming' do
    # 30.0 is both a visual peak and a transcript cue; it must survive.
    many = [{ seconds: 30.0, reason: 'the key moment' }] +
           (1..20).map { |i| { seconds: 50.0 + i, reason: "filler #{i}" } }
    plan = described_class.new(budget: 3, duration_s: 100.0).plan(delta_curve: delta, nominations: many)
    survivor = plan.find { |c| (c.seconds - 30.0).abs <= 2.0 }
    expect(survivor).not_to be_nil
    expect(survivor.sources).to include(:transcript, :delta)
  end

  # Each of these reproduces a measured failure of the first implementation.
  describe 'regressions' do
    it 'keeps coverage when the budget is fully claimed by the other signals' do
      # Measured before: budget 12 over 600s with 12 cues in the opening
      # minute returned frames only from 5s..60s, leaving the last 540
      # seconds with no frame at all.
      cues = (1..12).map { |i| { seconds: i * 5.0, reason: "cue #{i}" } }
      quiet = Mdai::Frames::DeltaCurve.new(
        (0..120).map { |i| Mdai::Frames::DeltaCurve::Sample.new(t: i * 5.0, score: 0.05) }
      )
      plan = described_class.new(budget: 12, duration_s: 600.0).plan(delta_curve: quiet, nominations: cues)

      expect(plan.size).to be <= 12
      expect(plan.last.seconds).to be > 400.0
      gaps = ([0.0] + plan.map(&:seconds) + [600.0]).each_cons(2).map { |a, b| b - a }
      expect(gaps.max).to be <= 150.0 # 3x average spacing at budget 12
    end

    it 'keeps transcript cues from across the timeline, not just the earliest' do
      # Measured before: 40 cues over 600s kept only 13.5s..89s.
      cues = (1..40).map { |i| { seconds: i * 15.0, reason: "cue #{i}" } }
      plan = described_class.new(budget: 12, duration_s: 600.0)
                            .plan(delta_curve: delta, nominations: cues)
      kept = plan.select { |c| c.sources.include?(:transcript) }.map(&:seconds)

      expect(kept).not_to be_empty
      expect(kept.max).to be > 300.0
    end

    it 'merges within the stated tolerance, not twice it' do
      # Chained candidates 1.9s apart must not all collapse into one.
      curveless = described_class.new(budget: 10, duration_s: 100.0)
      cues = [0.0, 1.9, 3.8, 5.7].map { |t| { seconds: t, reason: "at #{t}" } }
      plan = curveless.plan(delta_curve: nil, nominations: cues)

      expect(plan.size).to be > 1
    end
  end

  describe 'degradation' do
    it 'plans from visual deltas alone when there is no transcript' do
      plan = planner.plan(delta_curve: delta, nominations: [])
      expect(plan).not_to be_empty
      expect(plan.flat_map(&:sources).uniq).to include(:delta)
    end

    it 'plans from transcript cues alone when the delta scan failed' do
      plan = planner.plan(delta_curve: nil, nominations: nominations)
      expect(plan.map(&:seconds)).to include(10.0)
    end

    it 'returns nothing when neither signal exists' do
      expect(planner.plan(delta_curve: nil, nominations: [])).to eq([])
      expect(planner.plan(delta_curve: Mdai::Frames::DeltaCurve.new, nominations: [])).to eq([])
    end
  end
end
