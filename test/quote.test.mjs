import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { parseClaude, parseCodex, parseAgy } from '../quote.mjs'

const fixture = name => JSON.parse(readFileSync(new URL('./fixtures/' + name + '.json', import.meta.url), 'utf8'))
const claude = fixture('claude')
const codex = fixture('codex').result
const agy = fixture('agy')
const window = (label, used, resets_at, disabled = false) => ({ label, used, resets_at, disabled })
const success = (name, groups) => ({ id: name.toLowerCase(), name, ok: true, error: null, groups })

test('Claude, sessione e settimana in ora solare', () => {
  assert.deepEqual(parseClaude(claude, '2026-12-16'), success('Claude', [{ name: '', windows: [
    window('5h', 25, '2026-12-16T14:00:00.000Z'),
    window('7g', 65, '2026-12-20T20:00:00.000Z')
  ] }]))
})

test('Claude, cambio anno, minuti, ora legale e reset illeggibile', () => {
  const read = (reset, now) => parseClaude({ ...claude, result: 'Current week (Opus): 42% used · resets ' + reset }, now)
    .groups[0].windows[0]
  assert.deepEqual(read('Jan 1, 3:30pm (Europe/Rome)', '2026-12-31'), window('7g Opus', 42, '2027-01-01T14:30:00.000Z'))
  assert.deepEqual(read('Jul 1, 12am (Europe/Rome)', '2026-07-01'), window('7g Opus', 42, '2026-06-30T22:00:00.000Z'))
  for (const reset of ['?', 'Jul 1, 3pm (Zone/Unknown)', 'Feb 30, 2am (Europe/Rome)'])
    assert.deepEqual(read(reset, '2026-02-25'), window('7g Opus', 42, null))
})

test('Claude, stop per comando assente o diverso, turni o costo', () => {
  for (const changes of [{ local_command: undefined }, { local_command: 'chat' }, { num_turns: 1 }, { total_cost_usd: 0.001 }]) {
    const result = parseClaude({ ...claude, ...changes })
    assert.equal(result.ok, false)
    assert.equal(result.stop, true)
    assert.deepEqual(result.groups, [])
    assert.match(result.error, /modello/)
  }
})

test('Codex, secondi epoch e precedenza dei limiti per ID', () => {
  const expected = success('Codex', [{ name: '', windows: [
    window('5h', 5, '2026-12-16T18:12:43.000Z'),
    window('7g', 45, '2026-12-20T16:29:22.000Z')
  ] }])
  assert.deepEqual(parseCodex(codex), expected)
  assert.deepEqual(parseCodex({ rateLimits: codex.rateLimits }), expected)
  const extra = { primary: null, secondary: { usedPercent: 33, windowDurationMins: 1440 } }
  expected.groups.push({ name: 'extra', windows: [window('1g', 33, null)] })
  assert.deepEqual(parseCodex({ ...codex, rateLimitsByLimitId: { ...codex.rateLimitsByLimitId, extra } }), expected)
})

test('Antigravity, quota consumata e finestre disabilitate', () => {
  assert.deepEqual(parseAgy(agy), success('Antigravity', [
    { name: 'Gemini', windows: [window('7g', 100, '2026-12-20T15:02:18.000Z'), window('5h', 0, null, true)] },
    { name: 'Claude/GPT', windows: [window('7g', 100, '2026-12-19T13:25:44.000Z'), window('5h', 0, null, true)] }
  ]))
  const copy = structuredClone(agy)
  copy.command.data.groups[0].buckets[0].remaining_fraction = 0.744
  assert.equal(parseAgy(copy).groups[0].windows[0].used, 26)
})

test('Formato inatteso, nessuna percentuale inventata o dato privato', () => {
  const copy = structuredClone(agy)
  copy.command.data.groups[0].buckets[0].remaining_fraction = null
  for (const result of [
    parseClaude({ ...claude, result: 'Current week (secret@example.org): 10% used' }),
    parseCodex({ rateLimitsByLimitId: {} }), parseCodex({ rateLimits: { primary: null, secondary: null } }),
    parseCodex({ rateLimits: { primary: { windowDurationMins: 300, usedPercent: null } } }),
    parseAgy({}), parseAgy(copy)
  ]) {
    assert.equal(result.ok, false)
    assert.equal(result.error, 'Formato inatteso')
    assert.deepEqual(result.groups, [])
  }
})

test('Claude: senza conferma di consumo nullo si ferma', () => {
  for (const key of ['num_turns', 'total_cost_usd'])
    for (const value of [undefined, null, '0', -1, 1])
      assert.equal(parseClaude({ ...claude, [key]: value }).stop, true, `${key}=${value}`)
})

test('una quota quasi finita non risulta esaurita', () => {
  const used = fraction => {
    const copy = structuredClone(agy)
    copy.command.data.groups[0].buckets[0].remaining_fraction = fraction
    return parseAgy(copy).groups[0].windows[0].used
  }
  assert.deepEqual([0, 0.004, 0.01, 0.5, 1].map(used), [100, 99, 99, 50, 0])
})
