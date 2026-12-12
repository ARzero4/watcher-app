// Whether an address names something private: this machine, a home or office network, or an
// address that's never on the internet. Add-ons give addresses that the service fetches and
// the apps open, so none of them may lead into a friend's own network, nor back into the VPS:
// its own public addresses (WATCHER_OWN_ADDRESSES, a comma-separated list of addresses or ranges
// such as 203.0.113.7, 2001:db8:1:2::/64; deploy.sh writes it), the container's gateway and its
// own interfaces count as private too. A container reaching the host's public address arrives
// from inside, where nginx and other services may trust it.
import { readFileSync } from 'node:fs'
import { isIP } from 'node:net'
import { networkInterfaces } from 'node:os'

// IPv4 as a number, or null.
function ipv4(address) {
  const parts = address.split('.').map(Number)
  if (parts.length !== 4 || parts.some((p) => !Number.isInteger(p) || p < 0 || p > 255)) return null
  return parts.reduce((n, p) => n * 256 + p, 0)
}
const inRange = (n, base, bits) => {
  const size = 2 ** (32 - bits)
  return n >= ipv4(base) && n < ipv4(base) + size
}
const PRIVATE_V4 = [
  ['0.0.0.0', 8],
  ['10.0.0.0', 8],
  ['100.64.0.0', 10],
  ['127.0.0.0', 8],
  ['169.254.0.0', 16],
  ['172.16.0.0', 12],
  ['192.0.0.0', 24],
  ['192.168.0.0', 16],
  ['198.18.0.0', 15],
  ['224.0.0.0', 4],
  ['240.0.0.0', 4],
]
// Names that only mean something on the network they're used on.
const LOCAL_NAMES = /(^|\.)(localhost|local|lan|internal|home\.arpa)$/

// An address as the URL parser writes it, so shorthand like 127.1 or 0x7f.1 can't slip past.
function canonical(host) {
  try {
    return new URL(`http://${isIP(host) === 6 ? `[${host}]` : host}/`).hostname.replace(/^\[|\]$/g, '')
  } catch {
    return null
  }
}

// IPv6 as a 128-bit number, or null.
function ipv6(address) {
  const text = canonical(address)
  if (!text || isIP(text) !== 6) return null
  const halves = text.split('::')
  const groupsOf = (part) => (part ? part.split(':') : [])
  const left = groupsOf(halves[0])
  const right = halves.length === 2 ? groupsOf(halves[1]) : []
  const groups = [...left, ...Array(8 - left.length - right.length).fill('0'), ...right]
  if (groups.length !== 8 || !groups.every((g) => /^[0-9a-f]{1,4}$/.test(g))) return null
  return groups.reduce((n, g) => (n << 16n) | BigInt(parseInt(g, 16)), 0n)
}
const within6 = (n, base, bits) => {
  const shift = BigInt(128 - bits)
  return n >> shift === base >> shift
}
// Ranges that carry an IPv4 address inside an IPv6 one, which a host that routes them would
// deliver to that IPv4 address, private or not: NAT64 (64:ff9b::/96, and 64:ff9b:1::/48 for
// local use), 6to4 (2002::/16) and Teredo (2001::/32).
const CARRIERS_V6 = [
  ['64:ff9b::', 96],
  ['64:ff9b:1::', 48],
  ['2002::', 16],
  ['2001::', 32],
].map(([base, bits]) => [ipv6(base), bits])

// A list of addresses or ranges ("a.b.c.d", "a.b.c.d/n", "x:y::z", "x:y::/n") as ranges.
export function rangesOf(list) {
  const out = []
  for (const item of String(list ?? '').split(/[\s,]+/)) {
    if (!item) continue
    const [address, size] = item.replace(/^\[|\]$/g, '').split('/')
    const v4 = ipv4(address)
    if (v4 !== null) {
      const bits = size === undefined ? 32 : Number(size)
      if (Number.isInteger(bits) && bits >= 0 && bits <= 32) out.push({ family: 4, base: v4 - (v4 % 2 ** (32 - bits)), bits })
      continue
    }
    const v6 = ipv6(address)
    const bits = size === undefined ? 128 : Number(size)
    if (v6 !== null && Number.isInteger(bits) && bits >= 0 && bits <= 128) out.push({ family: 6, base: v6, bits })
  }
  return out
}

// The default routes' next hops, from Linux's /proc/net/route and /proc/net/ipv6_route as text.
export function gatewaysIn(route = '', route6 = '') {
  const found = []
  for (const line of route.split('\n').slice(1)) {
    const [, destination, gateway] = line.trim().split(/\s+/)
    if (destination !== '00000000' || !/^[0-9A-Fa-f]{8}$/.test(gateway ?? '') || /^0+$/.test(gateway)) continue
    found.push(gateway.match(/../g).map((h) => parseInt(h, 16)).reverse().join('.'))
  }
  for (const line of route6.split('\n')) {
    const [destination, length, , , next] = line.trim().split(/\s+/)
    if (destination !== '0'.repeat(32) || length !== '00' || !/^[0-9a-f]{32}$/.test(next ?? '') || /^0+$/.test(next)) continue
    found.push(next.match(/.{4}/g).join(':'))
  }
  return found
}
const readOr = (path) => {
  try {
    return readFileSync(path, 'utf8')
  } catch {
    return ''
  }
}

// This machine's own addresses, the gateway's and WATCHER_OWN_ADDRESSES', read once.
let own = null
function ownRanges() {
  if (own) return own
  const interfaces = []
  try {
    for (const list of Object.values(networkInterfaces())) for (const a of list ?? []) interfaces.push(a.address)
  } catch {
    // Not available here.
  }
  own = rangesOf([process.env.WATCHER_OWN_ADDRESSES ?? '', ...gatewaysIn(readOr('/proc/net/route'), readOr('/proc/net/ipv6_route')), ...interfaces].join(','))
  return own
}
// For tests: replaces the list (null: read again as above when next needed).
export function setOwnAddresses(list) {
  own = list === null ? null : rangesOf(Array.isArray(list) ? list.join(',') : list)
}
const isOwn = (family, n) =>
  ownRanges().some((r) =>
    r.family === family &&
    (family === 4 ? n - (n % 2 ** (32 - r.bits)) === r.base : within6(n, r.base, r.bits))
  )

export function isPrivateAddress(address) {
  const v4 = ipv4(address)
  if (v4 !== null) return PRIVATE_V4.some(([base, bits]) => inRange(v4, base, bits)) || isOwn(4, v4)
  const lower = (canonical(address) ?? address).toLowerCase()
  const mapped = lower.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/)
  if (mapped) return isPrivateAddress(mapped[1])
  // Refuses the hex forms of a mapped address, and the old IPv4-compatible ones, too.
  if (
    lower.startsWith('::') ||
    /^f[cd]/.test(lower) ||
    /^fe[89a-f]/.test(lower) ||
    lower.startsWith('ff')
  )
    return true
  const v6 = ipv6(lower)
  if (v6 === null) return true
  return CARRIERS_V6.some(([base, bits]) => within6(v6, base, bits)) || isOwn(6, v6)
}

// For a host as an add-on wrote it, before any DNS: a literal private address, a local name, or
// a bare name a home network would answer. Where the service fetches, it checks again after DNS.
export function isLocalHost(hostname) {
  const host = canonical(String(hostname ?? '').replace(/^\[|\]$/g, '').replace(/\.$/, ''))
  if (!host) return true
  if (isIP(host)) return isPrivateAddress(host)
  return LOCAL_NAMES.test(host) || !host.includes('.')
}

// The ports the service fetches add-ons on, as URL gives them: https's own ('', whether 443 was
// written or not: URL drops a scheme's default port) and 80. Anything else could reach a service
// on the VPS that its firewall keeps from the internet but not from a container.
export const FETCH_PORTS = new Set(['', '80'])
