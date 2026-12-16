import { spawn, execFile } from 'node:child_process'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'

function check(condition) {
  if (!condition) throw new Error('Formato inatteso')
}

function provider(name, error = null, groups = []) {
  return { id: name.toLowerCase(), name, ok: !error, error, groups }
}

function parse(name, read) {
  try {
    const groups = read()
    check(groups.length && groups.every(g => g.windows.length))
    return provider(name, null, groups)
  } catch {
    return provider(name, 'Formato inatteso')
  }
}

function title(value) {
  check(typeof value === 'string' && value.trim() && value.length <= 40 && !/[@\r\n]|\b(?:token|accountId|bearer)\b|sk-|eyJ\w+\./i.test(value))
  return value
}

function quota(label, used, reset, disabled = false) {
  check(Number.isFinite(used) && used >= 0 && used <= 100 && typeof disabled === 'boolean')
  // 100 solo se è davvero esaurita: 99,6% usato non deve diventare «finita»
  return { label, used: used < 100 ? Math.min(99, Math.round(used)) : 100, resets_at: reset == null ? null : new Date(reset).toISOString(), disabled }
}

function claudeReset(line, now) {
  const match = /resets\s+([A-Z][a-z]{2}) (\d{1,2}), (\d{1,2})(?::(\d{2}))?\s*(am|pm) \(([^)]+)\)/.exec(line)
  if (!match) return null
  const [, mon, day, h, min = 0, period, timeZone] = match
  try {
    const month = 'Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec'.split(' ').indexOf(mon) + 1
    const hour = +h % 12 + (period === 'pm' ? 12 : 0)
    check(h >= 1 && h <= 12)
    const current = Temporal.Instant.fromEpochMilliseconds(+new Date(now)).toZonedDateTimeISO(timeZone)
    const year = current.year + Math.round((current.month - month) / 12)
    return Temporal.ZonedDateTime.from({ timeZone, year, month, day: +day, hour, minute: +min },
      { overflow: 'reject', disambiguation: 'reject' }).epochMilliseconds
  } catch {
    return null
  }
}

export function parseClaude(obj, now = new Date()) {
  // Serve la conferma esplicita del consumo nullo: un campo mancante vale come un dubbio
  if (obj?.local_command !== 'usage' || obj.num_turns !== 0 || obj.total_cost_usd !== 0)
    return { ...provider('Claude', 'Possibile chiamata al modello. Interrogazioni sospese.'), stop: true }
  return parse('Claude', () => {
    check(!obj.is_error && typeof obj.result === 'string')
    const windows = []
    for (const line of obj.result.split(/\r?\n/)) {
      if (!/^\s*Current (session|week)\b/.test(line)) continue
      const [, model, percent] = /^\s*Current (?:session|week \((.+?)\)):\s*(\d+(?:\.\d+)?)% used\b/.exec(line)
      const label = !model ? '5h' : model === 'all models' ? '7g' : '7g ' + title(model)
      windows.push(quota(label, +percent, claudeReset(line, now)))
    }
    return [{ name: '', windows }]
  })
}

export function parseCodex(result) {
  return parse('Codex', () => {
    const limits = result.rateLimitsByLimitId ?? { [result.rateLimits.limitId ?? 'codex']: result.rateLimits }
    check(!Array.isArray(limits) && typeof limits === 'object')
    return Object.entries(limits).map(([id, limit]) => {
      const windows = [limit.primary, limit.secondary].filter(w => w != null).map(w => {
        const { windowDurationMins: m, usedPercent, resetsAt } = w
        check(Number.isInteger(m) && m > 0 && (resetsAt == null || Number.isInteger(resetsAt)))
        return quota(m % 1440 ? m / 60 + 'h' : m / 1440 + 'g', usedPercent, resetsAt == null ? null : resetsAt * 1000)
      })
      return { name: id === 'codex' ? '' : title(limit.limitName ?? id), windows }
    })
  })
}

export function parseAgy(obj) {
  return parse('Antigravity', () => {
    check(obj.status == null || obj.status === 'SUCCESS')
    return obj.command.data.groups.map(({ name, buckets }) => ({
      name: name === 'Gemini Models' ? 'Gemini' : name === 'Claude and GPT models' ? 'Claude/GPT' : title(name),
      windows: buckets.map(b => {
        check(Number.isFinite(b.remaining_fraction) && (b.reset_time == null || typeof b.reset_time === 'string'))
        return quota(b.window === 'weekly' ? '7g' : title(b.window), (1 - b.remaining_fraction) * 100, b.reset_time, b.disabled)
      })
    }))
  })
}

const win = process.platform === 'win32'
const hidden = { windowsHide: true }

function collect(name, command, args, parser, fallback) {
  const rpc = name === 'Codex'
  const failed = provider(name, 'Interrogazione fallita')
  return new Promise(resolve => {
    let child, done = false
    const timer = setTimeout(() => finish(provider(name, 'Tempo scaduto')), 30_000)

    function finish(value) {
      if (done) return
      done = true
      clearTimeout(timer)
      if (!child?.pid || child.exitCode !== null || child.signalCode !== null) return resolve(value)
      if (win) {
        // Mantieni aperto stdin di Codex finché taskkill può risalire dallo shim a tutti i figli.
        execFile(join(process.env.SystemRoot, 'System32', 'taskkill.exe'), ['/PID', String(child.pid), '/T', '/F'], { ...hidden, timeout: 5000 }, error => {
          child.stdin?.destroy()
          child.stdout.destroy()
          if (error) child.kill()
          resolve(error ? failed : value)
        })
      } else {
        child.kill('SIGKILL')
        resolve(value)
      }
    }

    function start(exe) {
      const proc = child = spawn(exe, args, { ...hidden, shell: win && rpc,
        stdio: [rpc ? 'pipe' : 'ignore', 'pipe', 'ignore'] })
      proc.on('error', error => {
        if (!done && error.code === 'ENOENT' && fallback && exe !== fallback) start(fallback)
        else finish(failed)
      })
      proc.stdout.on('error', () => finish(failed))
      let output = ''
      proc.on('close', code => {
        if (done || child !== proc) return
        if (rpc) return finish(failed)
        try {
          const result = parser(JSON.parse(output))
          finish(code && !result.stop ? failed : result)
        } catch {
          finish(provider(name, code ? 'Interrogazione fallita' : 'Formato inatteso'))
        }
      })
      if (!rpc) {
        proc.stdout.setEncoding('utf8').on('data', chunk => { output += chunk })
        return
      }

      const send = (method, id, params) => proc.stdin.write(JSON.stringify({ jsonrpc: '2.0', method, id, params }) + '\n')
      proc.stdin.on('error', () => finish(failed))
      let expected = 1
      const lines = createInterface({ input: proc.stdout })
      lines.on('error', () => finish(failed))
      lines.on('line', line => {
        if (done || !line.trim()) return
        try {
          const msg = JSON.parse(line)
          if (msg.id !== expected) return
          if (msg.error || !msg.result) return finish(failed)
          if (expected === 2) return finish(parser(msg.result))
          expected = 2
          send('initialized')
          send('account/rateLimits/read', 2, {})
        } catch {
          finish(provider(name, 'Formato inatteso'))
        }
      })
      send('initialize', 1, { clientInfo: { name: 'quote_widget', version: '1.0.0' } })
    }
    start(command)
  }).catch(() => failed)
}

if (import.meta.main) {
  // Ora di inizio, non di fine: se il PC va in sospensione a metà raccolta i dati risultano vecchi e il widget li rifà
  const generated_at = new Date().toISOString()
  const skip = new Set(process.argv.slice(2).filter(s => s.startsWith('--skip=')).flatMap(s => s.slice(7).split(',')))
  const run = (name, ...args) => skip.has(name.toLowerCase()) ? provider(name, 'saltato') : collect(name, ...args)
  const providers = await Promise.all([
    run('Claude', 'claude', ['-p', '/usage', '--output-format', 'json', '--no-session-persistence',
      '--strict-mcp-config', '--setting-sources', '', '--model', 'haiku', '--max-budget-usd', '0.01'],
      parseClaude, join(homedir(), '.local', 'bin', 'claude.exe')),
    run('Codex', win ? 'codex app-server' : 'codex', win ? [] : ['app-server'], parseCodex),
    run('Antigravity', 'agy', ['usage', '--json'], parseAgy,
      process.env.LOCALAPPDATA && join(process.env.LOCALAPPDATA, 'agy', 'bin', 'agy.exe'))
  ])
  console.log(JSON.stringify({ generated_at, providers }))
}
