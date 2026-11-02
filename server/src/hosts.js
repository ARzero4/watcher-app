// Whether an address names something private: this machine, a home or office network, or an
// address that's never on the internet. Add-ons give addresses that the service fetches and
// the apps open, so none of them may lead into a friend's own network.
import { isIP } from 'node:net'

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

export function isPrivateAddress(address) {
  const v4 = ipv4(address)
  if (v4 !== null) return PRIVATE_V4.some(([base, bits]) => inRange(v4, base, bits))
  const lower = (canonical(address) ?? address).toLowerCase()
  const mapped = lower.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/)
  if (mapped) return isPrivateAddress(mapped[1])
  // Refuses the hex forms of a mapped address, and the old IPv4-compatible ones, too.
  return (
    lower.startsWith('::') ||
    /^f[cd]/.test(lower) ||
    /^fe[89a-f]/.test(lower) ||
    lower.startsWith('ff')
  )
}

// For a host as an add-on wrote it, before any DNS: a literal private address, a local name, or
// a bare name a home network would answer. Where the service fetches, it checks again after DNS.
export function isLocalHost(hostname) {
  const host = canonical(String(hostname ?? '').replace(/^\[|\]$/g, '').replace(/\.$/, ''))
  if (!host) return true
  if (isIP(host)) return isPrivateAddress(host)
  return LOCAL_NAMES.test(host) || !host.includes('.')
}
