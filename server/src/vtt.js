// WebVTT from subtitle text, for the player: the server uses it on add-ons' files and
// the page on a viewer's own. Gives null for anything it can't read.

// An ASS time, like 0:01:02.50, as WebVTT writes it; null for one that isn't a time.
const stamp = (time) => {
  const parts = /^(\d{1,2}):(\d{1,2}):(\d{1,2})(?:\.(\d{1,3}))?$/.exec(time ?? '')
  if (!parts) return null
  const [, h, m, s, cs = '0'] = parts
  return `${h.padStart(2, '0')}:${m.padStart(2, '0')}:${s.padStart(2, '0')}.${cs.padEnd(3, '0')}`
}

// ASS and SSA: the words and timing. Their styling needs a renderer of its own. A line that
// can't be read, short of fields or with a time that isn't one, is left out.
function assToVtt(text) {
  const lines = text.split('\n')
  const format = lines
    .find((l) => /^Format:.*\bText\b/i.test(l) && /\bStart\b/i.test(l))
    ?.slice(7)
    .split(',')
    .map((f) => f.trim().toLowerCase())
  if (!format) return null
  const [start, end, words] = ['start', 'end', 'text'].map((f) => format.indexOf(f))
  if (start < 0 || end < 0 || words < 0) return null
  const cues = lines
    .filter((l) => l.startsWith('Dialogue:'))
    .map((l) => {
      const parts = l.slice(9).split(',')
      if (parts.length < format.length) return null
      const from = stamp(parts[start].trim())
      const to = stamp(parts[end].trim())
      if (!from || !to) return null
      const body = parts
        .slice(words)
        .join(',')
        .replace(/\{[^}]*\}/g, '')
        .replace(/\\[Nn]/g, '\n')
        .trim()
      return body && `${from} --> ${to}\n${body}`
    })
    .filter(Boolean)
  return cues.length ? `WEBVTT\n\n${cues.join('\n\n')}\n` : null
}

export function textToVtt(input) {
  try {
    const text = input
      .replace(/^\uFEFF/, '')
      .replace(/\r\n?/g, '\n')
      .trim()
    if (text.startsWith('WEBVTT')) return text
    if (/^\[Script Info\]/im.test(text) || /^Dialogue:/m.test(text)) return assToVtt(text)
    if (!/^\d+:\d{2}:\d{2},\d{3} --> /m.test(text)) return null
    const time = /(\d+:\d{2}:\d{2}),(\d{3})/g
    return `WEBVTT\n\n${text.replace(/^.*-->.*$/gm, (line) => line.replace(time, '$1.$2'))}\n`
  } catch {
    return null
  }
}
