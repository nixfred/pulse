.pragma library

// Helpers shared by the panel and its IPC handlers.
function clamp(value, low, high) {
    var n = Number(value)
    if (!isFinite(n)) return low
    return n < low ? low : n > high ? high : n
}

function pageIndex(pages, key) {
    for (var i = 0; i < pages.length; i++) if (pages[i].key === key) return i
    return -1
}

// Keep small changes within the same band from making the bar chatter.
// A new alert level must take precedence over the switch margin.
function nextAutoKey(current, leader, muted, margin) {
    if (!leader) return ''
    if (!current || muted || leader.stale || leader.concern > current.concern + margin)
        return leader.prefix
    if (leader.topConstraint && current.topConstraint &&
            leader.topConstraint.band !== current.topConstraint.band)
        return leader.prefix
    return current.prefix
}
