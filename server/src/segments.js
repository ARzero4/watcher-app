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
// doesn't, after a month, or after two weeks while it's still airing (the app says so, from the
// catalogue's status for the series), as someone may have added times for its new episodes.
const KNOWN_AGAIN = 14 * DAY
const NONE_AGAIN = 30 * DAY
const AIRING_NONE_AGAIN = 14 * DAY
// Kept times, and an episode found to have none, are asked for again only after six months, so
// looking at a series again asks only for its new episodes.
const TIMES_AGAIN = 180 * DAY
// Episodes asked for one series before the next series waiting has its turn, so one long series
// doesn't hold up the skip times of every other.
const TURN = 10
// How long an app's quick ask waits for IntroDB to be free before giving up: the app is waiting.
const QUICK_TURN = 3000
// Series waiting for their turn at most: while IntroDB is slow or says to wait, the queue (each
// series with its whole list of episodes) can't grow past this. One not queued is looked for again
// the next time an app asks.
export const QUEUE_MOST = 500
const keyOf = (imdb) => `segments:${imdb}`
const span = (s) =>
  s && Number.isFinite(s.start_sec) && Number.isFinite(s.end_sec) && s.end_sec > s.start_sec
    ? [s.start_sec, s.end_sec]
    : null
const known = (t) => Boolean(t && (t.intro || t.recap || t.credits))

// [reported] gives the times the apps reported for a series that are agreed enough to serve
// (segmentReports below), by "season:episode"; IntroDB's come first, part by part.
export function segmentFinder({ store, clock = Date.now, get, gap = 600, log = console.error, reported }) {
  get ??= (url, options) => fetch(url, options)
  const queue = []
  const queued = new Set()
  let working = false
  // Until when IntroDB asked us to slow down: a quick ask for a waiting app isn't made before it.
  let slowUntil = 0
  const pause = (ms) => new Promise((done) => setTimeout(done, ms))

  // One IntroDB request at a time for the whole service, the background's and an app's quick ask
  // alike. A quick ask ([first]) goes before the background's next, and gives up rather than
  // wait more than [most] ms for its turn. A turn is given straight to the next waiting.
  let asking = false
  const waiting = []
  function turn({ first = false, most = Infinity } = {}) {
    if (!asking) {
      asking = true
      return Promise.resolve(true)
    }
    return new Promise((done) => {
      const entry = {
        go: () => {
          clearTimeout(entry.timer)
          done(true)
        },
      }
      if (first) waiting.unshift(entry)
      else waiting.push(entry)
      if (Number.isFinite(most))
        entry.timer = setTimeout(() => {
          const at = waiting.indexOf(entry)
          if (at < 0) return
          waiting.splice(at, 1)
          done(false)
        }, most)
    })
  }
  const endTurn = () => {
    const next = waiting.shift()
    if (next) next.go()
    else asking = false
  }

  // One episode's times, or null when IntroDB has none; undefined when it couldn't be asked.
  // Not [patient] (an app is waiting on the answer), it gives up at the first trouble instead
  // of waiting for IntroDB to be ready again.
  async function ask(imdb, season, episode, { tries = 4, wait = gap, ms = 20_000, patient = true } = {}) {
    for (let attempt = 0; attempt < tries; attempt++) {
      await pause(wait)
      if (!(await turn({ first: !patient, most: patient ? Infinity : QUICK_TURN }))) return undefined
      // The request and its answer's body, read whole, are the turn.
      let answer = null
      let body = null
      try {
        answer = await get(`https://api.introdb.app/segments?imdb_id=${imdb}&season=${season}&episode=${episode}`, {
          headers: { 'user-agent': 'Watcher' },
          signal: AbortSignal.timeout(ms),
        })
        if (answer.status === 429 || answer.ok) body = await answer.json().catch(() => null)
        // Any other answer's body isn't wanted: let go of it, so its connection is freed now.
        else await Promise.resolve()
          .then(() => answer.body?.cancel?.())
          .catch(() => {})
      } catch {
        answer = null
      } finally {
        endTurn()
      }
      if (!answer) {
        if (!patient) return undefined
        await pause(5_000 * (attempt + 1))
        continue
      }
      if (answer.status === 404) return null
      if (answer.status === 429) {
        const until = Date.parse(body?.reset_at ?? '') - clock()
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
      if (!body) return null
      // Credits often have only a start: they run to the end of the episode.
      const credits =
        body.outro && Number.isFinite(body.outro.start_sec) ? (span(body.outro) ?? [body.outro.start_sec, null]) : null
      return { intro: span(body.intro), recap: span(body.recap), credits, at: clock() }
    }
    return undefined
  }

  // Asks under way, by series and episode, so an app's quick ask and the background's for the
  // same episode (or two apps' quick asks) share one IntroDB request. A quick ask that joins one
  // waits no longer than its own would have; the background's that joins a quick one which gave
  // up (it had no turn in time) asks again itself.
  const inFlight = new Map()
  function askShared(imdb, season, episode, options = {}) {
    const key = `${imdb} ${season}:${episode}`
    const quick = options.patient === false
    const running = inFlight.get(key)
    if (running) {
      if (quick) return within(running.answer, QUICK_TURN + (options.ms ?? 20_000))
      if (running.quick)
        return running.answer.then((times) => (times === undefined ? askShared(imdb, season, episode, options) : times))
      return running.answer
    }
    const answer = ask(imdb, season, episode, options).finally(() => {
      if (inFlight.get(key)?.answer === answer) inFlight.delete(key)
    })
    inFlight.set(key, { answer, quick })
    return answer
  }
  // [answer], or undefined after [ms].
  const within = (answer, ms) => {
    let timer
    const late = new Promise((done) => (timer = setTimeout(() => done(undefined), ms)))
    return Promise.race([answer, late]).finally(() => clearTimeout(timer))
  }

  // A series' turn: its next few episodes, saved as it goes, so a restart carries on where it
  // stopped. Marked done (with when) only at the end. An episode IntroDB has nothing for is kept
  // as such, so it isn't asked for again each time the series is looked at. True once the
  // series is done.
  async function step(job) {
    const { imdb } = job
    const saved = (await store.read(keyOf(imdb))) ?? { at: 0, has: null, episodes: {} }
    // What this turn learned, added to what's kept when it's written rather than written over
    // it: asking IntroDB takes minutes, and lookup() may keep an episode's times meanwhile.
    const learned = {}
    const learn = (key, times) => {
      saved.episodes[key] = times
      learned[key] = times
    }
    const save = (at, has) =>
      store.update(keyOf(imdb), (now) => {
        const episodes = { ...(now?.episodes ?? {}) }
        // Times found meanwhile aren't replaced by "none" from a later answer.
        for (const [key, times] of Object.entries(learned))
          if (known(times) || !known(episodes[key])) episodes[key] = times
        // lookup() found times meanwhile: the series is known after all, so it's looked at again.
        const knows = has || now?.has === true
        return { at: knows && !has ? 0 : at, has: knows, episodes }
      })
    if (!job.due) {
      const now = clock()
      job.due = job.episodes.filter(([s, e]) => {
        const t = saved.episodes[`${s}:${e}`]
        return !t || now - (t.at ?? 0) > TIMES_AGAIN
      })
    }
    const { due } = job
    // The first episode asked tells whether IntroDB knows the series at all. For one still
    // airing, its newest listed episode is asked too, as that's where new times turn up first.
    if (saved.has !== true && due.length) {
      const probes = job.airing && due.length > 1 ? [due[0], due.at(-1)] : [due[0]]
      const none = []
      let found = false
      for (const probe of probes) {
        const [s, e] = probe
        const times = await askShared(imdb, s, e)
        if (times === undefined) {
          if (found) break
          return true
        }
        if (known(times)) {
          learn(`${s}:${e}`, times)
          found = true
        } else if (times === null) none.push(`${s}:${e}`)
        due.splice(due.indexOf(probe), 1)
      }
      if (!found) {
        await save(clock(), false)
        return true
      }
      for (const key of none) learn(key, { none: true, at: clock() })
      saved.has = true
    }
    for (const [s, e] of due.splice(0, TURN)) {
      // An app's quick ask may have kept it since this series was queued.
      const kept = (await store.read(keyOf(imdb)))?.episodes?.[`${s}:${e}`]
      if (known(kept)) continue
      const times = await askShared(imdb, s, e)
      if (known(times)) learn(`${s}:${e}`, times)
      else if (times === null) learn(`${s}:${e}`, { none: true, at: clock() })
    }
    const done = due.length === 0
    await save(done ? clock() : 0, saved.has ?? false)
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
    // [airing]: the series is still airing, so one IntroDB had nothing for is looked at again
    // sooner. A series with none from IntroDB but agreed reports is 'ready'.
    async lookup(imdb, episodes, want = null, { airing = false } = {}) {
      let saved = await store.read(keyOf(imdb))
      const wantKey = want ? `${want[0]}:${want[1]}` : null
      if (wantKey && !saved?.episodes?.[wantKey] && saved?.has !== false && clock() >= slowUntil) {
        // Briefly: the app is waiting on it, and the rest of the series comes in the background.
        const times = await askShared(imdb, want[0], want[1], { tries: 1, wait: 0, ms: 6000, patient: false })
        if (known(times)) {
          saved = await store.update(keyOf(imdb), (now) => ({
            at: now?.at ?? 0,
            has: true,
            episodes: { ...(now?.episodes ?? {}), [wantKey]: times },
          }))
        }
      }
      const age = clock() - (saved?.at ?? 0)
      const again = saved?.has ? KNOWN_AGAIN : airing ? AIRING_NONE_AGAIN : NONE_AGAIN
      const fresh = saved && saved.at > 0 && age < again
      if (!fresh && !queued.has(imdb) && episodes.length && queue.length < QUEUE_MOST) {
        queued.add(imdb)
        queue.push({ imdb, episodes, airing })
        work()
      }
      const times = {}
      for (const [key, t] of Object.entries(saved?.episodes ?? {}))
        if (known(t)) times[key] = { intro: t.intro ?? null, recap: t.recap ?? null, credits: t.credits ?? null }
      const extra = reported ? await reported(imdb) : {}
      for (const [key, r] of Object.entries(extra)) {
        const t = times[key]
        times[key] = { intro: t?.intro ?? r.intro, recap: t?.recap ?? r.recap, credits: t?.credits ?? r.credits }
      }
      const has = saved?.has || Object.keys(extra).length > 0
      const state = queued.has(imdb) ? 'fetching' : has ? 'ready' : 'none'
      return { state, episodes: times }
    },
    // For tests: resolves once nothing is queued.
    idle: async () => {
      while (working || queue.length) await pause(10)
    },
  }
}

// Skip times the apps report for an episode that IntroDB had nothing for: found on the device by
// comparing episodes' sound ("matched", with how sure the match was, 0 to 1), or marked by a
// viewer in the player ("hand"). Each person keeps one report per part of an episode, a newer
// one replacing it, and a part is served only once it's agreed enough: two people's within 3 s
// of each other, or one from someone trusted to mark alone (config.skipMarkers): a hand mark,
// or a match at least 0.8 sure. One person's report alone, however sure its match, is never
// served to everyone, so a faulty matcher or one bad account can't put wrong skips on every
// screen. IntroDB's times still come first.
export const PARTS = ['intro', 'recap', 'credits']
// Reports one person may send in an hour.
export const REPORT_LIMIT = { count: 60, seconds: 60 * 60 }
const AGREE = 3
const SURE = 0.8
// Intros and recaps lie in an episode's first 20 minutes, credits in its last 20.
const EDGE = 20 * 60
// Each part's shortest and longest, in seconds; credits with no end run to the episode's end.
const SIZE = { intro: [3, 5 * 60], recap: [3, 10 * 60], credits: [3, EDGE] }
// What an episode can last: a minute to four hours.
const LENGTH = [60, 4 * 60 * 60]
const time = (n) => Math.round(n * 100) / 100
const whole = (n, least, most) => Number.isInteger(n) && n >= least && n <= most
const finite = (n) => typeof n === 'number' && Number.isFinite(n)

// A report as the service keeps it, or a string saying what's wrong with it. Anything doubtful
// is refused whole rather than kept in part.
export function checkReport(body) {
  const { imdb, season, episode, method, confidence } = body
  const length = body.length ?? null
  if (typeof imdb !== 'string' || !SHOW.test(imdb)) return 'That isn’t a series.'
  if (!whole(season, 1, 200) || !whole(episode, 1, 20000)) return 'That isn’t an episode.'
  if (method !== 'matched' && method !== 'hand') return 'How they were found is missing.'
  if (method === 'matched' && !(finite(confidence) && confidence >= 0 && confidence <= 1))
    return 'A match needs how sure it is, from 0 to 1.'
  if (length != null && !(finite(length) && length >= LENGTH[0] && length <= LENGTH[1]))
    return 'That episode length can’t be right.'
  const parts = {}
  for (const part of PARTS) {
    const given = body[part]
    if (given == null) continue
    const start = given?.start
    const end = given?.end ?? null
    if (!finite(start) || start < 0 || (end !== null && !finite(end))) return `The ${part} needs a start and end.`
    if (part !== 'credits' && end === null) return `The ${part} needs an end.`
    if (end !== null && (end - start < SIZE[part][0] || end - start > SIZE[part][1]))
      return `The ${part} is too short or too long.`
    if (part === 'credits') {
      // Credits lie in the last 20 minutes of the episode's length, which the player knows, or
      // else of where they end.
      const last = length ?? end
      if (last === null) return 'Credits need the episode’s length or their end.'
      if (last < LENGTH[0] || last > LENGTH[1]) return 'That episode length can’t be right.'
      if (start < last - EDGE || start > last - SIZE.credits[0] || (end !== null && end > last + 1))
        return 'The credits must be in the episode’s last 20 minutes.'
    } else if (end > EDGE || (length != null && end > length))
      return `The ${part} must be in the episode’s first 20 minutes.`
    parts[part] = [time(start), end === null ? null : time(end)]
  }
  if (!Object.keys(parts).length) return 'There are no times in it.'
  return { imdb, season, episode, method, confidence: method === 'matched' ? confidence : null, parts }
}

// Two reports of a part agree when they start, and end, within a few seconds of each other.
// Credits with no end run to the episode's end, so for those only the starts are compared.
function alike(a, b, part) {
  if (Math.abs(a.start_sec - b.start_sec) > AGREE) return false
  if (a.end_sec === null || b.end_sec === null) return part === 'credits' || a.end_sec === b.end_sec
  return Math.abs(a.end_sec - b.end_sec) <= AGREE
}

// What's served for one part of an episode from its reports, or null: a trusted hand mark (the
// newest), else the largest group of different people that agrees, at its middle, else a
// trusted person's surest strong match.
export function settle(reports, part, trusted = new Set()) {
  const span = (r) => [r.start_sec, r.end_sec]
  const newest = (a, b) => b.at - a.at
  const own = reports.filter((r) => r.method === 'hand' && trusted.has(r.username)).sort(newest)[0]
  if (own) return span(own)
  let group = null
  for (const r of [...reports].sort(newest)) {
    // One report per person, the newest, so a group is always of different people.
    const people = new Set()
    const together = reports
      .filter((o) => alike(r, o, part))
      .sort(newest)
      .filter((o) => !people.has(o.username) && people.add(o.username))
    if (together.length >= 2 && together.length > (group?.length ?? 0)) group = together
  }
  if (group) {
    const mean = (ns) => time(ns.reduce((sum, n) => sum + n, 0) / ns.length)
    const ends = group.map((r) => r.end_sec)
    return [mean(group.map((r) => r.start_sec)), ends.includes(null) ? null : mean(ends)]
  }
  const sure = reports
    .filter((r) => r.method === 'matched' && r.confidence >= SURE && trusted.has(r.username))
    .sort((a, b) => b.confidence - a.confidence || newest(a, b))[0]
  return sure ? span(sure) : null
}

export function segmentReports({ db, clock = Date.now, trusted = [] }) {
  const markers = new Set(trusted)
  const put = db.prepare(
    `INSERT INTO segment_reports VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT (imdb, season, episode, part, user_id) DO UPDATE SET
       start_sec = excluded.start_sec, end_sec = excluded.end_sec, method = excluded.method,
       confidence = excluded.confidence, at = excluded.at`
  )
  // Only people whose accounts are open count.
  const ofSeries = db.prepare(
    `SELECT r.season, r.episode, r.part, r.start_sec, r.end_sec, r.method, r.confidence, r.at, u.username
     FROM segment_reports r JOIN users u ON u.id = r.user_id
     WHERE r.imdb = ? AND u.status = 'active'`
  )
  return {
    // Keeps a checked report (checkReport) as this person's for each part it has.
    add(user, report) {
      const { imdb, season, episode, method, confidence, parts } = report
      db.exec('BEGIN IMMEDIATE')
      try {
        for (const [part, [start, end]] of Object.entries(parts))
          put.run(imdb, season, episode, part, user, start, end, method, confidence, clock())
        db.exec('COMMIT')
      } catch (error) {
        db.exec('ROLLBACK')
        throw error
      }
    },
    // The parts agreed enough to serve for a series, by "season:episode", in IntroDB's shape.
    agreed(imdb) {
      const by = new Map()
      for (const r of ofSeries.all(imdb)) {
        const key = `${r.season}:${r.episode}`
        if (!by.has(key)) by.set(key, { intro: [], recap: [], credits: [] })
        by.get(key)[r.part]?.push(r)
      }
      const times = {}
      for (const [key, parts] of by) {
        const t = Object.fromEntries(PARTS.map((part) => [part, settle(parts[part], part, markers)]))
        if (t.intro || t.recap || t.credits) times[key] = t
      }
      return times
    },
  }
}
