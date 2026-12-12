// Watch together, through the service alone (no device ever reaches another directly). Each
// signed-in app keeps one stream open here (GET /v1/live, Server-Sent Events). Someone starts a
// room for what they're watching and reads its six-letter code out to friends, on other accounts
// (there are no links). Each plays the same title on their own copy; the room holds only where it
// is (playing or paused, the place, and when that was so), and every change one of them makes
// goes to the rest through their streams. Everyone in a room is equal: anyone plays, pauses,
// skips or changes the episode, and the room carries on when the one who started it leaves.
//
// Waiting for everyone: after a change, a member whose copy is loading says so (POST
// /v1/rooms/status, state "loading"); the room then stands still (`held` names who it waits for)
// until they all say they're ready, or 10 s have passed, and goes on from where it stood. Once
// per member for each change. Members' states (ready, loading, behind, and how far) show to the
// others; those reports reach the streams at most twice a second. Apps from before 1.0.23 never
// report, so never hold a room; they see a held room as paused for a moment.
//
// A change can carry an id the app chose (`change`), given back with the room it made, so an app
// knows its own change come back down its stream. GET /v1/time is the service's clock alone, for
// the apps to measure it against theirs.
//
// The streams also carry news for every app (hidden.js's new version).
//
// Play on another device (POST /v1/live/command and /v1/live/status) and a room's reactions
// (POST /v1/rooms/react) were taken out on 11 Dec 2026: older apps asking for them get the usual
// 404, which they take as the device not being reached, and they're no longer told of the
// person's other devices, so they don't offer it. GET /v1/rooms/mine went the same day: no app
// ever asked (the stream's `room` event says it).
//
// An account disabled or deleted (admin.js) loses its streams and its place in a room at once.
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
  // How long a room waits for members still loading after a change, and how often members'
  // states reach the streams at most.
  holdMs: 10 * 1000,
  statusGapMs: 500,
}

const STATES = new Set(['loading', 'ready', 'behind'])
const CHANGE = /^[A-Za-z0-9_-]{1,40}$/

// No 0, O, 1, I or L, so a code survives being read out.
const ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'
const ROOM_CODE = /^[A-Z2-9]{6}$/
const SLUG = /^[a-z0-9][a-z0-9-]{0,99}$/
const EPISODE = /^\d{1,4}:\d{1,5}$/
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

const event = (name, data) => `event: ${name}\ndata: ${JSON.stringify(data)}\n\n`

export function liveHub({ clock = Date.now, limits = LIVE, timers = { set: setTimeout, clear: clearTimeout } } = {}) {
  limits = { ...LIVE, ...limits }
  const later = (fn, ms) => {
    const t = timers.set(fn, ms)
    t?.unref?.()
    return t
  }
  // Each device's open stream, by the device's id.
  const streams = new Map()
  // Rooms by code, and the room each person is in.
  const rooms = new Map()
  const roomOf = new Map()

  // ---- Streams ----

  // `greet`: more events ([name, data] pairs) to send as the stream opens, after hello.
  function open(me, { greet = [] } = {}) {
    const encoder = new TextEncoder()
    let stream
    const body = new ReadableStream({
      start(controller) {
        const old = streams.get(me.deviceId)
        stream = {
          userId: me.user.id,
          name: me.user.username,
          deviceId: me.deviceId,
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
    if (streams.get(stream.deviceId) === stream) streams.delete(stream.deviceId)
  }

  // ---- Rooms ----

  const view = (room) => ({
    code: room.code,
    slug: room.slug,
    ep: room.ep,
    title: room.title,
    // Standing still while it waits for someone.
    playing: room.playing && room.held.size === 0,
    position: room.position,
    at: room.at,
    version: room.version,
    by: room.by,
    // Who started it, while they're in it: only a name now (anyone steers), kept for older apps'
    // "You joined Ravi's room".
    host: room.members.get(room.host)?.name ?? null,
    // The id the app that made this change gave it; none for anything else (a hold, a join).
    change: room.change ?? null,
    // Whom the room is waiting for, standing still meanwhile.
    held: [...room.held].map((id) => room.members.get(id)?.name).filter(Boolean),
    members: [...room.members.values()].map((m) => ({
      name: m.name,
      on: streams.get(m.deviceId)?.userId === m.userId,
      state: m.state ?? 'loading',
      behindBy: m.state === 'behind' ? m.behindBy ?? 0 : 0,
    })),
  })

  const broadcast = (room, name, data) => {
    for (const m of room.members.values()) {
      const s = streams.get(m.deviceId)
      if (s?.userId === m.userId) s.push(name, { ...data, now: clock() })
    }
  }
  const tellRoom = (room) => {
    timers.clear(room.soon)
    room.soon = null
    room.told = clock()
    broadcast(room, 'room', { room: view(room) })
  }
  // Members' states only: at most twice a second, the newest of them.
  const tellSoon = (room) => {
    if (room.soon) return
    const wait = (room.told ?? -Infinity) + limits.statusGapMs - clock()
    if (wait <= 0) return tellRoom(room)
    room.soon = later(() => {
      room.soon = null
      if (rooms.get(room.code) === room) tellRoom(room)
    }, wait)
  }

  // Where the film is now, by the room.
  const placeOf = (room, now = clock()) =>
    room.playing && room.held.size === 0
      ? Math.round((room.position + Math.max(0, now - room.at) / 1000) * 1000) / 1000
      : room.position

  // The room stops waiting (everyone it waited for ready, or the time up): on from where it
  // stood.
  function goOn(room) {
    timers.clear(room.holdEnds)
    room.holdEnds = null
    room.held.clear()
    room.at = clock()
    room.version += 1
    room.change = null
    tellRoom(room)
  }

  function tidyRooms() {
    const now = clock()
    for (const room of rooms.values()) {
      const anyoneOn = [...room.members.values()].some((m) => streams.get(m.deviceId)?.userId === m.userId)
      if (anyoneOn) room.touched = now
      if (now - room.created > limits.roomMs || now - room.touched > limits.roomIdleMs) close(room)
    }
  }

  function close(room) {
    timers.clear(room.holdEnds)
    timers.clear(room.soon)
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
    // The room carries on as it was; it no longer waits for one who left.
    if (room.held.delete(me.user.id) && room.held.size === 0) return goOn(room)
    tellRoom(room)
  }

  const member = (me) => ({
    userId: me.user.id,
    name: me.user.username,
    deviceId: me.deviceId,
    state: 'loading',
    behindBy: 0,
    // The change (its version) this member last held the room for.
    heldFor: 0,
  })
  const changeOf = (body) => (typeof body.change === 'string' && CHANGE.test(body.change) ? body.change : null)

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
      // The version of the last change members can wait for, and when it was.
      changed: 1,
      changedAt: now,
      change: changeOf(body),
      held: new Set(),
    }
    rooms.set(code, room)
    roomOf.set(me.user.id, code)
    const made = view(room)
    room.change = null
    return { room: made, now }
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
    room.members.set(me.user.id, { ...member(me), heldFor: room.members.get(me.user.id)?.heldFor ?? 0 })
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
    // A change ends any wait: it's the new place everyone goes to.
    timers.clear(room.holdEnds)
    room.holdEnds = null
    room.held.clear()
    room.playing = body.playing
    room.position = position
    room.at = clock()
    room.version += 1
    room.changed = room.version
    room.changedAt = room.at
    room.change = changeOf(body)
    room.by = me.user.username
    room.touched = room.at
    tellRoom(room)
    // The id goes with this change's own word only, not later news of the room.
    const made = view(room)
    room.change = null
    return { room: made, now: room.at }
  }

  // A member says how their copy is doing: loading, ready (playing or paused with the room), or
  // behind, at [pos]. Loading just after a change holds the room for them, once for that change.
  function status(me, body) {
    const room = inRoom(me, body)
    if (!STATES.has(body.state)) throw bad()
    const pos = body.pos == null ? null : seconds(body.pos)
    const m = room.members.get(me.user.id)
    const now = clock()
    m.state = body.state
    m.behindBy = body.state === 'behind' && pos !== null ? Math.max(0, Math.round((placeOf(room, now) - pos) * 10) / 10) : 0
    room.touched = now
    if (
      body.state === 'loading' &&
      room.playing &&
      m.heldFor !== room.changed &&
      now - room.changedAt <= limits.holdMs
    ) {
      m.heldFor = room.changed
      if (room.held.size === 0) {
        // Standing still where it is now, until they're ready or the wait is up.
        room.position = placeOf(room, now)
        room.at = now
        room.version += 1
        room.change = null
        room.holdEnds = later(() => {
          if (rooms.get(room.code) === room) goOn(room)
        }, limits.holdMs)
      }
      room.held.add(me.user.id)
      tellRoom(room)
    } else if (body.state !== 'loading' && room.held.delete(me.user.id) && room.held.size === 0) {
      goOn(room)
    } else {
      tellSoon(room)
    }
    // A change id said with it is given back, so the app knows its own word.
    return { ok: true, change: changeOf(body), now }
  }

  // An account disabled or deleted: its streams closed and its room left, at once.
  function drop(userId) {
    const room = rooms.get(roomOf.get(userId))
    if (room) leaveAny({ user: { id: userId } })
    for (const stream of [...streams.values()]) if (stream.userId === userId) gone(stream)
  }

  return {
    open,
    create,
    join,
    leave,
    state,
    status,
    drop,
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
