// The two places a reading comes from, each as the `raw` of a message for `publish`
// (docs/usage-guard/core.md, "Readings"). Only the fields the guard needs are passed on.

/** `$.session.usage()`'s windows, or null when it has none: before the first response, or off a plan. */
export function fromUsage(usage) {
  const rows = usage?.rateLimits
  if (!Array.isArray(rows) || rows.length === 0) return null
  return { rateLimits: rows.map(({ kind, percentUsed, resetsAt }) => ({ kind, percentUsed, resetsAt })) }
}

/**
 * The windows in the answer of the app's `get_usage` tool, or null when it has none to use. How old
 * that answer is, is not known, so a window without a reset time is left out: nothing in it would
 * show that it is of a window that has ended.
 */
export function fromApp(result) {
  if (result?.isError) return null
  for (const block of result?.content ?? []) {
    let plan
    try { plan = JSON.parse(block.text)?.plan } catch { continue }
    if (plan?.status !== 'ok' || !Array.isArray(plan.windows)) continue
    const windows = plan.windows
      .filter((w) => !Number.isNaN(Date.parse(w?.resetsAt)))
      .map(({ label, percentUsed, resetsAt }) => ({ label, percentUsed, resetsAt }))
    return windows.length > 0 ? { plan: { status: 'ok', windows } } : null
  }
  return null
}
