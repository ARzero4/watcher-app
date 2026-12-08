// Two things done live, through the service alone (no device ever reaches another directly):
//
// Play on another of my devices. Each signed-in app keeps one stream open here (GET /v1/live,
// Server-Sent Events), which is how the service knows which of a person's devices are on, and
// how it hands one of them what another asks: open this title at this place, play, pause, skip,
// the next episode, the volume, subtitles. The device being steered says how it's playing
// (POST /v1/live/status), which the other shows as its remote.
//
// Watch together. Someone starts a room for what they're watching and passes its code to
// friends, on other accounts. Each plays the same title on their own copy; the room holds only
// where it is (playing or paused, the place, and when that was so), and every change one of them
// makes goes to the rest through their streams. Quick reactions go the same way.
//
// Everything is in memory: nothing here is kept past a restart, and the apps simply connect
// again. Small limits keep it so.
import { randomInt } from 'node:crypto'

import { AccountError } from './accounts.js'

export const LIVE = {
  // A comment down each stream this often, so nginx and phones' networks keep it open.
  keepAlive: 20 * 1000,
  // A stream is closed after this long and the app opens another with its newest session, so
  // one doesn't outlive the session it began with.
  streamMs: 5 * 60 * 1000,
  rooms: 200,
  members: 10,
  // A room nobody in it has a stream open to is let go after this long; any room after the
  // longest.
  roomIdleMs: 30 * 60 * 1000,
  roomMs: 8 * 60 * 60 * 1000,
  // One reaction a person this often.
  reactionMs: 700,
}

// No 0, O, 1, I or L, so a code survives being read out.
const ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'
const ROOM_CODE = /^[A-Z2-9]{6}$/
const SLUG = /^[a-z0-9][a-z0-9-]{0,99}$/
const EPISODE = /^\d{1,4}:\d{1,5}$/
export const REACTIONS = ['👍', '😂', '😮', '😢', '❤️', '🔥']
const COMMANDS = new Set([
  'open', 'play', 'pause', 'toggle', 'seek', 'skip', 'next', 'volume', 'subtitles',
  'skipPart', 'sound', 'subtitleLang',
])
const CHOICE = /^[A-Za-z0-9:_-]{1,40}$/
// A short list of choices (sound tracks, subtitle languages) a remote offers, each an id and a
// name, checked and cut down.
function choicesOf(list, most = 30) {
  if (!Array.isArray(list)) return undefined
  return list
    .filter((c) => c && typeof c.id === 'string' && CHOICE.test(c.id) && typeof c.label === 'string')
    .slice(0, most)
    .map((c) => ({ id: c.id, label: c.label.slice(0, 80) }))
}

const bad = (what = 'Bad request.') => new AccountError(400, 'BAD_REQUEST', what)
const seconds = (n, most = 24 * 60 * 60) =>
  typeof n === 'number' && Number.isFinite(n) && n >= 0 && n <= most ? Math.round(n * 1000) / 1000 : null

// A title and episode as the apps name them: the catalogue's slug and "season:episode".
function titleOf(body) {
  const slug = typeof body.slug === 'string' && SLUG.test(body.slug) ? body.slug : null
  if (!slug) throw bad('A title is needed.')
  const ep = body.ep == null || body.ep === '' ? null : String(body.ep)
  if (ep !== null && !EPISODE.test(ep)) throw bad('That episode can’t be told.')
  const title = typeof body.title === 'string' ? body.title.slice(0, 200) : ''
  return { slug, ep, title }
}

// What a device being steered says of itself, checked and cut down to what a remote shows.
function statusOf(body) {
  const out = { playing: body.playing === true }
  if (body.slug != null) Object.assign(out, titleOf(body))
  for (const key of ['position', 'duration']) {
    const n = seconds(body[key])
    if (n !== null) out[key] = n
  }
  if (typeof body.volume === 'number' && body.volume >= 0 && body.volume <= 2) out.volume = body.volume
  if (typeof body.subtitles === 'boolean') out.subtitles = body.subtitles
  if (typeof body.hasNext === 'boolean') out.hasNext = body.hasNext
  // The steered device's own "Skip by", and the intro or recap it offers to skip now.
  if (Number.isInteger(body.skip) && body.skip > 0 && body.skip <= 600) out.skip = body.skip
  if (body.skipOffer === 'intro' || body.skipOffer === 'recap') out.skipOffer = body.skipOffer
  // Its sound tracks and subtitle languages, and the ones in use ('' for subtitles off).
  const sounds = choicesOf(body.sounds)
  if (sounds) out.sounds = sounds
  const languages = choicesOf(body.subtitleLangs, 60)
  if (languages) out.subtitleLangs = languages
  if (typeof body.sound === 'string' && CHOICE.test(body.sound)) out.sound = body.sound
  if (typeof body.subtitleLang === 'string' && (body.subtitleLang === '' || CHOICE.test(body.subtitleLang)))
    out.subtitleLang = body.subtitleLang
  return out
}

// A command from one device to another of the same person's, checked.
function commandOf(body) {
  const type = body.type
  if (!COMMANDS.has(type)) throw bad('That can’t be asked of a device.')
  switch (type) {
    case 'open': {
      const position = seconds(body.position ?? 0)
      if (position === null) throw bad()
      return { type, ...titleOf(body), position }
    }
    case 'seek': {
      const at = seconds(body.at)
      if (at === null) throw bad()
      return { type, at }
    }
    case 'skip':
    case 'volume': {
      const by = body.by
      const most = type === 'skip' ? 600 : 1
      if (typeof by !== 'number' || !Number.isFinite(by) || Math.abs(by) > most) throw bad()
      return { type, by }
    }
    case 'subtitles':
      if (typeof body.on !== 'boolean') throw bad()
      return { type, on: body.on }
    case 'sound':
      if (typeof body.id !== 'string' || !CHOICE.test(body.id)) throw bad()
      return { type, id: body.id }
    case 'subtitleLang':
      if (typeof body.lang !== 'string' || (body.lang !== '' && !CHOICE.test(body.lang))) throw bad()
      return { type, lang: body.lang }
    default:
      return { type }
  }
}

const event = (name, data) => `event: ${name}\ndata: ${JSON.stringify(data)}\n\n`

export function liveHub({ clock = Date.now, limits = LIVE } = {}) {
  // Each device's open stream, by the device's id.
  const streams = new Map()
  // Rooms by code, and the room each person is in.
  const rooms = new Map()
  const roomOf = new Map()
  const reacted = new Map()

  const send = (deviceId, name, data) => streams.get(deviceId)?.push(name, { ...data, now: clock() })
  const mine = (userId) => [...streams.values()].filter((s) => s.userId === userId)

  // The person's other devices that are on, each with how it last said it was playing.
  const devicesFor = (stream) =>
    mine(stream.userId)
      .filter((s) => s.deviceId !== stream.deviceId)
      .map((s) => ({ id: s.deviceId, label: s.label, kind: s.kind, status: s.status ?? null }))
  const tellDevices = (userId) => {
    for (const s of mine(userId)) s.push('devices', { devices: devicesFor(s), now: clock() })
  }

  // ---- Streams ----

  // `greet`: more events ([name, data] pairs) to send as the stream opens, after hello.
  function open(me, { label, kind, greet = [] }) {
    const encoder = new TextEncoder()
    let stream
    const body = new ReadableStream({
      start(controller) {
        const old = streams.get(me.deviceId)
        stream = {
          userId: me.user.id,
          name: me.user.username,
          deviceId: me.deviceId,
          label,
          kind,
          status: null,
          push(name, data) {
            try {
              controller.enqueue(encoder.encode(event(name, data)))
            } catch {
              // Closed already.
            }
          },
          close() {
            clearInterval(this.alive)
            clearTimeout(this.ends)
            try {
              controller.close()
            } catch {
              // Closed already.
            }
          },
        }
        streams.set(me.deviceId, stream)
        // A device that opened another stream (after a dropped connection) is on the new one.
        old?.close()
        controller.enqueue(encoder.encode(`retry: 3000\n\n`))
        stream.push('hello', { device: me.deviceId, name: me.user.username, now: clock() })
        for (const [name, data] of greet) stream.push(name, { ...data, now: clock() })
        // The room this person is in, or none (one gone in a restart is let go of by the app).
        const room = rooms.get(roomOf.get(me.user.id))
        stream.push('room', { room: room ? view(room) : null, now: clock() })
        stream.alive = setInterval(() => stream.push('ping', { now: clock() }), limits.keepAlive)
        stream.alive.unref?.()
        stream.ends = setTimeout(() => gone(stream), limits.streamMs)
        stream.ends.unref?.()
        tellDevices(me.user.id)
      },
      cancel() {
        gone(stream)
      },
    })
    return new Response(body, {
      headers: {
        'Content-Type': 'text/event-stream; charset=utf-8',
        'Cache-Control': 'no-store',
        'X-Accel-Buffering': 'no',
        'X-Content-Type-Options': 'nosniff',
      },
    })
  }

  function gone(stream) {
    if (!stream) return
    stream.close()
    if (streams.get(stream.deviceId) !== stream) return
    streams.delete(stream.deviceId)
    tellDevices(stream.userId)
  }

  // ---- Play on another device ----

  function command(me, body) {
    const to = typeof body.to === 'string' ? streams.get(body.to) : null
    // Only the same person's devices, and never itself; one that's off isn't told apart from
    // one that doesn't exist.
    if (!to || to.userId !== me.user.id || to.deviceId === me.deviceId)
      throw new AccountError(404, 'NOT_ONLINE', 'That device isn’t on.')
    const from = streams.get(me.deviceId)
    send(to.deviceId, 'command', { from: me.deviceId, fromLabel: from?.label ?? '', command: commandOf(body) })
    return { ok: true }
  }

  function status(me, body) {
    const stream = streams.get(me.deviceId)
    if (!stream) throw new AccountError(409, 'NOT_LIVE', 'Open the live stream first.')
    stream.status = { ...statusOf(body), at: clock() }
    for (const s of mine(me.user.id))
      if (s.deviceId !== me.deviceId) s.push('status', { from: me.deviceId, status: stream.status, now: clock() })
    return { ok: true }
  }

  // ---- Rooms ----

  const view = (room) => ({
    code: room.code,
    slug: room.slug,
    ep: room.ep,
    title: room.title,
    playing: room.playing,
    position: room.position,
    at: room.at,
    version: room.version,
    by: room.by,
    host: room.members.get(room.host)?.name ?? null,
    members: [...room.members.values()].map((m) => ({
      name: m.name,
      on: streams.get(m.deviceId)?.userId === m.userId,
    })),
  })

  const broadcast = (room, name, data) => {
    for (const m of room.members.values()) {
      const s = streams.get(m.deviceId)
      if (s?.userId === m.userId) s.push(name, { ...data, now: clock() })
    }
  }
  const tellRoom = (room) => broadcast(room, 'room', { room: view(room) })

  function tidyRooms() {
    const now = clock()
    for (const room of rooms.values()) {
      const anyoneOn = [...room.members.values()].some((m) => streams.get(m.deviceId)?.userId === m.userId)
      if (anyoneOn) room.touched = now
      if (now - room.created > limits.roomMs || now - room.touched > limits.roomIdleMs) close(room)
    }
  }

  function close(room) {
    rooms.delete(room.code)
    for (const id of room.members.keys()) if (roomOf.get(id) === room.code) roomOf.delete(id)
    broadcast(room, 'room', { room: null, closed: room.code })
  }

  function leaveAny(me) {
    const room = rooms.get(roomOf.get(me.user.id))
    if (!room) return
    room.members.delete(me.user.id)
    roomOf.delete(me.user.id)
    if (room.members.size === 0) return close(room)
    // The room carries on with the one who joined first after its host.
    if (room.host === me.user.id) room.host = room.members.keys().next().value
    tellRoom(room)
  }

  const member = (me) => ({ userId: me.user.id, name: me.user.username, deviceId: me.deviceId })

  function create(me, body) {
    tidyRooms()
    const title = titleOf(body)
    const position = seconds(body.position ?? 0)
    if (position === null) throw bad()
    leaveAny(me)
    if (rooms.size >= limits.rooms)
      throw new AccountError(503, 'ROOMS_FULL', 'Too many rooms are open. Try again later.')
    let code
    do code = Array.from({ length: 6 }, () => ALPHABET[randomInt(ALPHABET.length)]).join('')
    while (rooms.has(code))
    const now = clock()
    const room = {
      code,
      ...title,
      playing: body.playing === true,
      position,
      at: now,
      version: 1,
      by: me.user.username,
      host: me.user.id,
      members: new Map([[me.user.id, member(me)]]),
      created: now,
      touched: now,
    }
    rooms.set(code, room)
    roomOf.set(me.user.id, code)
    return { room: view(room), now }
  }

  // Null for a code that isn't a room, so the caller can count wrong guesses.
  function join(me, body) {
    tidyRooms()
    const code = typeof body.code === 'string' ? body.code.toUpperCase().replace(/[^A-Z0-9]/g, '') : ''
    const room = ROOM_CODE.test(code) ? rooms.get(code) : null
    if (!room) return null
    if (!room.members.has(me.user.id)) {
      if (room.members.size >= limits.members) throw new AccountError(409, 'ROOM_FULL', 'That room is full.')
      if (roomOf.get(me.user.id) !== code) leaveAny(me)
    }
    room.members.set(me.user.id, member(me))
    roomOf.set(me.user.id, code)
    room.touched = clock()
    tellRoom(room)
    return { room: view(room), now: clock() }
  }

  function inRoom(me, body) {
    const room = rooms.get(roomOf.get(me.user.id))
    if (!room || (body.code != null && body.code !== room.code))
      throw new AccountError(404, 'NO_ROOM', 'You’re not in that room.')
    // The member's device is the one asking now, so the room reaches it there.
    room.members.get(me.user.id).deviceId = me.deviceId
    return room
  }

  function leave(me, body) {
    inRoom(me, body)
    leaveAny(me)
    return { ok: true }
  }

  // Playing or paused, a new place, or another title or episode: from any member, for all.
  function state(me, body) {
    const room = inRoom(me, body)
    const position = seconds(body.position)
    if (position === null || typeof body.playing !== 'boolean') throw bad()
    if (body.slug != null) Object.assign(room, titleOf(body))
    room.playing = body.playing
    room.position = position
    room.at = clock()
    room.version += 1
    room.by = me.user.username
    room.touched = room.at
    tellRoom(room)
    return { room: view(room), now: room.at }
  }

  function react(me, body) {
    const room = inRoom(me, body)
    if (!REACTIONS.includes(body.reaction)) throw bad('That reaction isn’t one of the room’s.')
    const last = reacted.get(me.user.id) ?? 0
    if (clock() - last < limits.reactionMs) throw new AccountError(429, 'TOO_MANY', 'One at a time.')
    reacted.set(me.user.id, clock())
    broadcast(room, 'reaction', { name: me.user.username, reaction: body.reaction })
    return { ok: true }
  }

  function mineNow(me) {
    const room = rooms.get(roomOf.get(me.user.id))
    return { room: room ? view(room) : null, now: clock() }
  }

  return {
    open,
    command,
    status,
    create,
    join,
    leave,
    state,
    react,
    room: mineNow,
    tidyRooms,
    // To every stream open, whoever's: news for all the apps (hidden.js's new version, say).
    everyone(name, data) {
      for (const s of streams.values()) s.push(name, { ...data, now: clock() })
    },
    // For tests and the admin: how much is open.
    get counts() {
      return { streams: streams.size, rooms: rooms.size }
    },
  }
}
