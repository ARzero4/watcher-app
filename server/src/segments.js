// Where each episode's intro, recap and end credits are, found per series and only for series
// someone plays. An app asks here when it doesn't have an episode's times; the first ask for a
// series has the service fetch every episode of it from IntroDB, once, in the background, and
// keep them for every app after. Nothing is fetched in bulk ahead.
//
// IntroDB answers one episode at a time: one request at a time for the whole service, a pause
// between, and a wait whenever it says to slow down.
export const SHOW = /^tt\d{7,10}$/
const DAY = 24 * 60 * 60 * 1000
// A series IntroDB knows is looked at again after two weeks, for its new episodes; one it
// doesn't, after a month.
const KNOWN_AGAIN = 14 * DAY
const NONE_AGAIN = 30 * DAY
// Kept times, and an episode found to have none, are asked for again only after six months, so
// looking at a series again asks only for its new episodes.
const TIMES_AGAIN = 180 * DAY
// Episodes asked for one series before the next series waiting has its turn, so one long series
// doesn't hold up the skip times of every other.
const TURN = 10
const keyOf = (imdb) => `segments:${imdb}`
const span = (s) =>
  s && Number.isFinite(s.start_sec) && Number.isFinite(s.end_sec) && s.end_sec > s.start_sec
    ? [s.start_sec, s.end_sec]
    : null
const known = (t) => Boolean(t && (t.intro || t.recap || t.credits))

export function segmentFinder({ store, clock = Date.now, get, gap = 600, log = console.error }) {
  get ??= (url, options) => fetch(url, options)
  const queue = []
  const queued = new Set()
  let working = false
  // Until when IntroDB asked us to slow down: a quick ask for a waiting app isn't made before it.
  let slowUntil = 0
  const pause = (ms) => new Promise((done) => setTimeout(done, ms))

  // One episode's times, or null when IntroDB has none; undefined when it couldn't be asked.
  // Not [patient] (an app is waiting on the answer), it gives up at the first trouble instead
  // of waiting for IntroDB to be ready again.
  async function ask(imdb, season, episode, { tries = 4, wait = gap, ms = 20_000, patient = true } = {}) {
    for (let attempt = 0; attempt < tries; attempt++) {
      await pause(wait)
      let answer
      try {
        answer = await get(`https://api.introdb.app/segments?imdb_id=${imdb}&season=${season}&episode=${episode}`, {
          headers: { 'user-agent': 'Watcher' },
          signal: AbortSignal.timeout(ms),
        })
      } catch {
        if (!patient) return undefined
        await pause(5_000 * (attempt + 1))
        continue
      }
      if (answer.status === 404) return null
      if (answer.status === 429) {
        const body = await answer.json().catch(() => ({}))
        const until = Date.parse(body.reset_at ?? '') - clock()
        const wait = until > 0 ? Math.min(until, 15 * 60_000) : 60_000
        slowUntil = Math.max(slowUntil, clock() + wait)
        if (!patient) return undefined
        await pause(wait)
        continue
      }
      if (!answer.ok) {
        if (!patient) return undefined
        await pause(5_000 * (attempt + 1))
        continue
      }
      const body = await answer.json().catch(() => null)
      if (!body) return null
      // Credits often have only a start: they run to the end of the episode.
      const credits =
        body.outro && Number.isFinite(body.outro.start_sec) ? (span(body.outro) ?? [body.outro.start_sec, null]) : null
      return { intro: span(body.intro), recap: span(body.recap), credits, at: clock() }
    }
    return undefined
  }

  // A series' turn: its next few episodes, saved as it goes, so a restart carries on where it
  // stopped. Marked done (with when) only at the end. An episode IntroDB has nothing for is kept
  // as such, so it isn't asked for again each time the series is looked at. True once the
  // series is done.
  async function step(job) {
    const { imdb } = job
    const saved = (await store.read(keyOf(imdb))) ?? { at: 0, has: null, episodes: {} }
    if (!job.due) {
      const now = clock()
      job.due = job.episodes.filter(([s, e]) => {
        const t = saved.episodes[`${s}:${e}`]
        return !t || now - (t.at ?? 0) > TIMES_AGAIN
      })
    }
    const { due } = job
    // The first episode asked tells whether IntroDB knows the series at all.
    if (saved.has !== true && due.length) {
      const [s, e] = due[0]
      const first = await ask(imdb, s, e)
      if (first === undefined) return true
      if (!known(first)) {
        await store.write(keyOf(imdb), { at: clock(), has: false, episodes: saved.episodes }, null)
        return true
      }
      saved.episodes[`${s}:${e}`] = first
      saved.has = true
      due.shift()
    }
    for (const [s, e] of due.splice(0, TURN)) {
      const times = await ask(imdb, s, e)
      if (known(times)) saved.episodes[`${s}:${e}`] = times
      else if (times === null) saved.episodes[`${s}:${e}`] = { none: true, at: clock() }
    }
    const done = due.length === 0
    await store.write(keyOf(imdb), { ...saved, at: done ? clock() : 0, has: saved.has ?? false }, null)
    return done
  }

  // Series take turns, a few episodes each, in the order they were asked for.
  async function work() {
    if (working) return
    working = true
    try {
      while (queue.length) {
        const job = queue.shift()
        let done = true
        try {
          done = await step(job)
        } catch (error) {
          log('skip times:', error?.message)
        }
        if (done) queued.delete(job.imdb)
        else queue.push(job)
      }
    } finally {
      working = false
    }
  }

  return {
    // What's known for a series now: its times by "season:episode", and whether it's ready,
    // known to have none, or being fetched. A series not yet fetched, or due again, is queued.
    // [want] is the episode playing: when its times aren't kept and the series isn't known to
    // have none, it's asked for at once, so even the first episode played gets its buttons.
    async lookup(imdb, episodes, want = null) {
      let saved = await store.read(keyOf(imdb))
      const wantKey = want ? `${want[0]}:${want[1]}` : null
      if (wantKey && !saved?.episodes?.[wantKey] && saved?.has !== false && clock() >= slowUntil) {
        // Briefly: the app is waiting on it, and the rest of the series comes in the background.
        const times = await ask(imdb, want[0], want[1], { tries: 1, wait: 0, ms: 6000, patient: false })
        if (known(times)) {
          saved = await store.update(keyOf(imdb), (now) => ({
            at: now?.at ?? 0,
            has: true,
            episodes: { ...(now?.episodes ?? {}), [wantKey]: times },
          }))
        }
      }
      const age = clock() - (saved?.at ?? 0)
      const fresh = saved && saved.at > 0 && age < (saved.has ? KNOWN_AGAIN : NONE_AGAIN)
      if (!fresh && !queued.has(imdb) && episodes.length) {
        queued.add(imdb)
        queue.push({ imdb, episodes })
        work()
      }
      const times = {}
      for (const [key, t] of Object.entries(saved?.episodes ?? {}))
        if (known(t)) times[key] = { intro: t.intro ?? null, recap: t.recap ?? null, credits: t.credits ?? null }
      const state = queued.has(imdb) ? 'fetching' : saved?.has ? 'ready' : 'none'
      return { state, episodes: times }
    },
    // For tests: resolves once nothing is queued.
    idle: async () => {
      while (working || queue.length) await pause(10)
    },
  }
}
