// WebVTT from subtitle text, for the player: the server uses it on add-ons' files and
// the page on a viewer's own. Gives null for anything it can't read.

const stamp = (time) => {
  const [h, m, rest] = time.split(':')
  const [s, cs = '0'] = rest.split('.')
  return `${h.padStart(2, '0')}:${m}:${s}.${cs.padEnd(3, '0').slice(0, 3)}`
}

// ASS and SSA: the words and timing. Their styling needs a renderer of its own.
function assToVtt(text) {
  const lines = text.split('\n')
  const format = lines
    .find((l) => /^Format:.*\bText\b/i.test(l) && /\bStart\b/i.test(l))
    ?.slice(7)
    .split(',')
    .map((f) => f.trim().toLowerCase())
  if (!format) return null
  const [start, end, words] = ['start', 'end', 'text'].map((f) => format.indexOf(f))
  const cues = lines
    .filter((l) => l.startsWith('Dialogue:'))
    .map((l) => {
      const parts = l.slice(9).split(',')
      const body = parts
        .slice(words)
        .join(',')
        .replace(/\{[^}]*\}/g, '')
        .replace(/\\[Nn]/g, '\n')
        .trim()
      return body && `${stamp(parts[start].trim())} --> ${stamp(parts[end].trim())}\n${body}`
    })
    .filter(Boolean)
  return cues.length ? `WEBVTT\n\n${cues.join('\n\n')}\n` : null
}

export function textToVtt(input) {
  const text = input
    .replace(/^\uFEFF/, '')
    .replace(/\r\n?/g, '\n')
    .trim()
  if (text.startsWith('WEBVTT')) return text
  if (/^\[Script Info\]/im.test(text) || /^Dialogue:/m.test(text)) return assToVtt(text)
  if (!/^\d+:\d{2}:\d{2},\d{3} --> /m.test(text)) return null
  const time = /(\d+:\d{2}:\d{2}),(\d{3})/g
  return `WEBVTT\n\n${text.replace(/^.*-->.*$/gm, (line) => line.replace(time, '$1.$2'))}\n`
}
