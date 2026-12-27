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

// The chip identifies the resource. Use the line below the number for
// the unit and a short status. Keep the full text for the tooltip and IPC.
var compactStatus = {
    THROTTLING: 'LIMIT', SATURATED: 'FULL', CONTENDED: 'WAIT',
    'LOW ROOM': 'LOW', 'LOW SPACE': 'LOW', SWAPPING: 'SWAP', STALLING: 'STALL',
    'VRAM FULL': 'VRAM!', 'POWER CAP': 'CAP', 'LINK SPEED': 'LINK',
    AVAILABLE: 'AVAIL'
}

// Network names and addresses are user data, even when they look like rates.
function barReadout(domain, auto, clear, constraint) {
    if (!domain) return {value: '—', caption: 'WAITING', full: 'WAITING FOR TELEMETRY'}
    var ok = auto && clear && !domain.stale
    var detail = domain.stale ? 'OFFLINE' : !auto ? domain.tag : ok ? 'OK' : constraint
    var name = domain.sectionTitle.toUpperCase()
    var reading = domain.headline
    var literal = domain.prefix === 'net' && domain.mode >= 3
    var parts = literal ? null : /^(-?\d+(?:\.\d+)?) ([KMGT]iB|GHz|W|ms|dBm|[MG]bit\/s)$/.exec(reading)
    var label = !literal && Object.prototype.hasOwnProperty.call(compactStatus, detail)
        ? compactStatus[detail] : detail
    var unit = parts ? parts[2] : ok ? domain.prefix.toUpperCase() : ''
    return {
        value: parts ? parts[1] : reading,
        caption: unit ? unit + ' ' + label : label,
        full: ok ? 'ALL CLEAR' : name + ' · ' + detail
    }
}
