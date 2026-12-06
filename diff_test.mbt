///|
test "compare_profiles detects regressions, improvements, and triggers CI gate exit code 1" {
  let baseline = fixture_profile([
    { location_ids: [2UL, 1UL], values: [50L, 500L], labels: [], },
    { location_ids: [3UL, 1UL], values: [10L, 100L], labels: [], },
  ])
  let candidate = fixture_profile([
    { location_ids: [2UL, 1UL], values: [40L, 400L], labels: [], },
    { location_ids: [3UL, 1UL], values: [40L, 400L], labels: [], },
  ])

  let policy = @moon-pprof.gate_policy(
    max_total_regression_pct=Some(20.0),
    max_func_cum_regression_pct=Some(50.0),
    min_abs_delta=50L,
  )
  let diff = @moon-pprof.compare_profiles(baseline, candidate, policy~)
  assert_eq(diff.baseline_total, 600L)
  assert_eq(diff.candidate_total, 800L)
  assert_eq(diff.delta_total, 200L)
  assert_eq(diff.delta_total_pct, 33.33)
  assert_eq(diff.gate.passed, false)
  assert_eq(diff.gate.exit_code, 1)
  assert_true(diff.gate.violations.length() >= 2)

  // slowSort regressed +300 (+300%)
  let mut saw_slow = false
  let mut saw_fast = false
  for entry in diff.entries {
    if entry.name == "app.slowSort" {
      saw_slow = true
      assert_eq(entry.delta_cum, 300L)
      assert_eq(entry.classification, "regressed")
    }
    if entry.name == "app.fastHash" {
      saw_fast = true
      assert_eq(entry.delta_cum, -100L)
      assert_eq(entry.classification, "improved")
    }
  }
  assert_true(saw_slow && saw_fast)
}

///|
test "compare_profiles normalized mode compares share deltas independent of run duration" {
  // Candidate ran twice as long with identical proportions -> zero share drift -> gate passes.
  let baseline = fixture_profile([
    { location_ids: [2UL, 1UL], values: [5L, 50L], labels: [], },
    { location_ids: [3UL, 1UL], values: [5L, 50L], labels: [], },
  ])
  let candidate = fixture_profile([
    { location_ids: [2UL, 1UL], values: [10L, 100L], labels: [], },
    { location_ids: [3UL, 1UL], values: [10L, 100L], labels: [], },
  ])
  let policy = @moon-pprof.gate_policy(
    max_func_cum_regression_pct=Some(5.0),
    normalize=true,
  )
  let diff = @moon-pprof.compare_profiles(baseline, candidate, policy~)
  assert_eq(diff.normalized, true)
  assert_eq(diff.gate.passed, true)
  assert_eq(diff.gate.exit_code, 0)
  for entry in diff.entries {
    assert_eq(entry.delta_cum_share_pp, 0.0)
    assert_eq(entry.classification, "unchanged")
  }
}

///|
fn gate_fixture(fast : Int64, slow : Int64) -> @moon-pprof.Profile {
  fixture_profile([
    { location_ids: [2UL, 1UL], values: [fast, fast], labels: [], },
    { location_ids: [3UL, 1UL], values: [slow, slow], labels: [], },
  ])
}

///|
test "raw gates detect growth displayed at the threshold and include the minimum delta" {
  let baseline = gate_fixture(100_000L, 0L)
  let candidate = gate_fixture(110_001L, 0L)
  let policy = @moon-pprof.gate_policy(
    max_total_regression_pct=Some(10.0),
    max_func_cum_regression_pct=Some(10.0),
    min_abs_delta=10_001L,
  )
  let report = @moon-pprof.compare_profiles(baseline, candidate, policy~)
  assert_eq(report.delta_total_pct, 10.0)
  assert_eq(report.gate.violations.length(), 4)
  let exact = @moon-pprof.compare_profiles(
    baseline,
    gate_fixture(110_000L, 0L),
    policy={ ..policy, min_abs_delta: 10_000L, },
  )
  assert_true(exact.gate.passed)
  let below_min = @moon-pprof.compare_profiles(baseline, candidate, policy={
    ..policy,
    min_abs_delta: 10_002L,
  })
  assert_true(below_min.gate.passed)
}

///|
test "normalized function gate uses unrounded share and inclusive excess cost" {
  let policy = @moon-pprof.gate_policy(
    max_func_cum_regression_pct=Some(0.5),
    min_abs_delta=501L,
    normalize=true,
  )
  let report = @moon-pprof.compare_profiles(
    gate_fixture(50_000L, 50_000L),
    gate_fixture(50_501L, 49_499L),
    policy~,
  )
  assert_true(
    report.gate.violations.any(message => message.contains("app.fastHash")),
  )
  let shrinking = @moon-pprof.compare_profiles(
    gate_fixture(50_000L, 50_000L),
    gate_fixture(20_501L, 19_499L),
    policy~,
  )
  assert_false(shrinking.gate.passed)
}

///|
test "normalized diff still gates raw total growth" {
  let report = @moon-pprof.compare_profiles(
    gate_fixture(50L, 50L),
    gate_fixture(60L, 60L),
    policy=@moon-pprof.gate_policy(
      max_total_regression_pct=Some(15.0),
      normalize=true,
    ),
  )
  assert_eq(report.gate.violations.length(), 1)
  assert_true(report.gate.violations[0].has_prefix("total"))
}

///|
test "new hotspots exceed even very high percentage limits" {
  let report = @moon-pprof.compare_profiles(
    gate_fixture(100L, 0L),
    gate_fixture(100L, 1L),
    policy=@moon-pprof.gate_policy(max_func_cum_regression_pct=Some(1000.0)),
  )
  assert_eq(report.gate.violations.length(), 1)
  assert_true(report.gate.violations[0].contains("from zero"))
}
