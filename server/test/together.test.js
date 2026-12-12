// Watch together's rooms (together.js) on their own, with a clock and timers the test moves.
import assert from 'node:assert/strict'
import { test } from 'node:test'

import { liveHub } from '../src/together.js'

function fakeTime(start = 1_000_000) {
  let now = start
  let timers = []
  let next = 1
  return {
    clock: () => now,
    timers: {
      set(fn, ms) {
        const t = { id: next++, at: now + ms, fn }
        timers.push(t)
        return t
      },
      clear(t) {
        timers = timers.filter((x) => x !== t)
      },
    },
    // On by [ms], firing what's due on the way.
    pass(ms) {
      const end = now + ms
      for (;;) {
        const due = timers.filter((t) => t.at <= end).sort((a, b) => a.at - b.at)[0]
        if (!due) break
        timers = timers.filter((t) => t !== due)
        now = due.at
        due.fn()
      }
      now = end
    },
  }
}

const person = (name) => ({ user: { id: `id-${name}`, username: name }, deviceId: `dev-${name}` })

// A member's stream, its events read as they come.
function listen(hub, me) {
  const events = []
  const reader = hub.open(me).body.getReader()
  const decoder = new TextDecoder()
  let buffer = ''
  ;(async () => {
    for (;;) {
      const { value, done } = await reader.read().catch(() => ({ done: true }))
      if (done) break
      buffer += decoder.decode(value, { stream: true })
      let at
      while ((at = buffer.indexOf('\n\n')) >= 0) {
        const block = buffer.slice(0, at)
        buffer = buffer.slice(at + 2)
        const name = /^event: (.+)$/m.exec(block)?.[1]
        const data = /^data: (.+)$/m.exec(block)?.[1]
        if (name) events.push({ name, data: JSON.parse(data) })
      }
    }
  })()
  return {
    // The room events come so far, let go once read.
    async rooms() {
      await new Promise((r) => setTimeout(r, 5))
      const got = events.filter((e) => e.name === 'room').map((e) => e.data.room)
      events.length = 0
      return got
    },
    close: () => reader.cancel(),
  }
}

function setUp() {
  const time = fakeTime()
  const hub = liveHub({ clock: time.clock, timers: time.timers })
  const ravi = person('ravi')
  const sita = person('sita')
  const tom = person('tom')
  const streams = [listen(hub, ravi), listen(hub, sita), listen(hub, tom)]
  const { code } = hub.create(ravi, { slug: 'heat', title: 'Heat', position: 0, playing: true, change: 'r1' }).room
  hub.join(sita, { code })
  hub.join(tom, { code })
  return { time, hub, ravi, sita, tom, code, streams, done: () => streams.forEach((s) => s.close()) }
}

test('after a change the room waits for those loading, and goes on when they are ready', async () => {
  const { time, hub, ravi, sita, tom, code, streams, done } = setUp()
  await streams[0].rooms()
  time.pass(5000)
  const moved = hub.state(ravi, { code, playing: true, position: 600, change: 'c-7' })
  // The change's id comes back with it, and only with it.
  assert.equal(moved.room.change, 'c-7')
  const v = moved.room.version
  time.pass(400)
  hub.status(sita, { code, state: 'loading', pos: 600 })
  hub.status(tom, { code, state: 'loading', pos: 600 })
  let room = (await streams[0].rooms()).at(-1)
  assert.deepEqual(room.held, ['sita', 'tom'])
  assert.equal(room.playing, false, 'standing still meanwhile')
  assert.equal(room.position, 600.4)
  assert.equal(room.change, null)
  assert.ok(room.version > v)
  time.pass(1000)
  hub.status(sita, { code, state: 'ready', pos: 600.4 })
  room = (await streams[0].rooms()).at(-1)
  assert.deepEqual(room.held, ['tom'])
  time.pass(2000)
  hub.status(tom, { code, state: 'ready', pos: 600.4 })
  room = (await streams[1].rooms()).at(-1)
  assert.deepEqual([room.held, room.playing, room.position, room.at], [[], true, 600.4, time.clock()])
  done()
})

test('a wait ends after 10 s, and each member holds the room once for each change', async () => {
  const { time, hub, ravi, sita, code, streams, done } = setUp()
  hub.state(ravi, { code, playing: true, position: 100 })
  hub.status(sita, { code, state: 'loading', pos: 100 })
  assert.deepEqual((await streams[0].rooms()).at(-1).held, ['sita'])
  time.pass(9999)
  assert.deepEqual((await streams[0].rooms()).length, 0)
  time.pass(1)
  let room = (await streams[0].rooms()).at(-1)
  assert.deepEqual([room.held, room.playing, room.position], [[], true, 100])
  // Loading again for the same change: no second wait; she's shown loading.
  time.pass(1000)
  hub.status(sita, { code, state: 'loading', pos: 100 })
  time.pass(600)
  room = (await streams[0].rooms()).at(-1)
  assert.deepEqual(room.held, [])
  assert.equal(room.playing, true)
  assert.equal(room.members.find((m) => m.name === 'sita').state, 'loading')
  // A new change: she may hold it again. Loading long after a change never holds.
  hub.state(ravi, { code, playing: true, position: 200 })
  hub.status(sita, { code, state: 'loading', pos: 200 })
  assert.deepEqual((await streams[0].rooms()).at(-1).held, ['sita'])
  hub.status(sita, { code, state: 'ready', pos: 200 })
  hub.state(ravi, { code, playing: true, position: 300 })
  time.pass(11_000)
  hub.status(sita, { code, state: 'loading', pos: 300 })
  time.pass(600)
  assert.deepEqual((await streams[0].rooms()).at(-1).held, [])
  // A paused room has nothing to wait for.
  hub.state(ravi, { code, playing: false, position: 300 })
  hub.status(sita, { code, state: 'loading', pos: 300 })
  time.pass(600)
  assert.deepEqual((await streams[0].rooms()).at(-1).held, [])
  done()
})

test('a holder leaving lets the room go on; the starter leaving changes nothing', async () => {
  const { hub, ravi, sita, tom, code, streams, done } = setUp()
  hub.state(sita, { code, playing: true, position: 50 })
  hub.status(tom, { code, state: 'loading' })
  hub.leave(tom, { code })
  let room = (await streams[0].rooms()).at(-1)
  assert.deepEqual([room.held, room.playing], [[], true])
  // Ravi started it and leaves: the room carries on, steered by anyone, with no one in charge.
  hub.leave(ravi, { code })
  room = (await streams[1].rooms()).at(-1)
  assert.equal(room.host, null)
  assert.deepEqual(room.members.map((m) => m.name), ['sita'])
  hub.state(sita, { code, playing: false, position: 52 })
  done()
})

test('members’ states reach the others at most twice a second, the newest of them', async () => {
  const { time, hub, sita, tom, code, streams, done } = setUp()
  hub.state(sita, { code, playing: true, position: 0 })
  time.pass(1000)
  await streams[0].rooms()
  hub.status(sita, { code, state: 'ready', pos: 1 })
  hub.status(tom, { code, state: 'ready', pos: 1 })
  time.pass(100)
  hub.status(tom, { code, state: 'behind', pos: 0.1 })
  hub.status(sita, { code, state: 'ready', pos: 1.1 })
  let got = await streams[0].rooms()
  assert.equal(got.length, 1, 'the first at once')
  time.pass(400)
  got = await streams[0].rooms()
  assert.equal(got.length, 1, 'the rest together, half a second on')
  const tomNow = got[0].members.find((m) => m.name === 'tom')
  assert.deepEqual([tomNow.state, tomNow.behindBy], ["behind", 1])
  assert.equal(got[0].members.find((m) => m.name === 'sita').state, 'ready')
  time.pass(2000)
  assert.equal((await streams[0].rooms()).length, 0)
  // Wrong states are refused; a change id said is given back.
  assert.throws(() => hub.status(tom, { code, state: 'asleep' }), { status: 400 })
  assert.equal(hub.status(tom, { code, state: 'ready', change: 'x1' }).change, 'x1')
  done()
})

test('older apps: a change without an id, never a wait', async () => {
  const { hub, ravi, code, streams, done } = setUp()
  const moved = hub.state(ravi, { code, playing: true, position: 10 })
  assert.equal(moved.room.change, null)
  assert.deepEqual(moved.room.held, [])
  const room = (await streams[1].rooms()).at(-1)
  assert.deepEqual([room.playing, room.position, room.by], [true, 10, 'ravi'])
  done()
})
