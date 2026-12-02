/**
 * 系统监控 HUD · Host 半边
 *
 * 1. 收集 DSH 侧信息：在线状态、Web 地址、会话列表 / 运行状态；
 * 2. 把信息写成 %DSH_HOME%\system-hud\state.json，桌面组件读它；
 * 3. 盯着组件的心跳文件，掉线就用 wscript 无窗口拉起；
 * 4. 监听组件写的 open.json（点击某个会话），用 SSE 推给网页端；
 * 5. 注册 /x-system-hud/pending 和 /x-system-hud/events，网页端收到就 openSession。
 */

import { spawn } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync, renameSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

export const name = 'system-hud'

const HERE = dirname(fileURLToPath(import.meta.url))
const WIDGET_DIR = join(HERE, 'widget')
const VBS = join(WIDGET_DIR, 'start.vbs')

const sessions = new Map()
const subscribers = new Set()
let pendingSeq = 0
let pendingSessionId = null
let pendingAt = 0
let clientPolls = 0
let lastClientPollAt = 0
let lastSpawn = 0

function stateDir() {
  return join(process.env.DSH_HOME || join(homedir(), '.dsh'), 'system-hud')
}

function ensureDir() {
  const dir = stateDir()
  mkdirSync(dir, { recursive: true })
  return dir
}

function summaryOf(item) {
  const id = String(item?.sessionId || item?.id || '')
  if (!id) return undefined
  const projections = item?.projections?.values || item?.projections || {}
  const title = String(projections.title || item?.title || '').trim()
  return {
    id,
    title,
    running: item?.running === true,
    updatedAt: Number(item?.updatedAt || 0),
    cwd: item?.cwd === undefined ? null : String(item.cwd),
    origin: item?.origin === undefined ? null : String(item.origin),
    blank: item?.blank === true,
    parent: item?.parentSessionId === undefined ? null : String(item.parentSessionId),
  }
}

function upsert(item) {
  const row = summaryOf(item)
  if (!row) return
  const old = sessions.get(row.id)
  sessions.set(row.id, { ...old, ...row })
}

function mergeStatus(sessionId, running) {
  const id = String(sessionId || '')
  if (!id) return
  const old = sessions.get(id)
  if (old) {
    sessions.set(id, { ...old, running })
  } else {
    sessions.set(id, {
      id, title: '', running, updatedAt: Date.now(), cwd: null, origin: null, blank: false, parent: null,
    })
  }
}

async function refresh(client, logger) {
  try {
    if (!client?.list) return
    const value = await client.list({}, AbortSignal.timeout(8000))
    const items = Array.isArray(value?.items) ? value.items : []
    const seen = new Set()
    for (const item of items) {
      const row = summaryOf(item)
      if (!row) continue
      seen.add(row.id)
      sessions.set(row.id, row)
    }
    for (const id of Array.from(sessions.keys())) {
      if (!seen.has(id)) sessions.delete(id)
    }
  } catch (error) {
    logger?.warn?.(`system-hud: 读取会话列表失败 ${error?.message || error}`)
  }
}

function writeState(ctx) {
  try {
    const dir = ensureDir()
    const now = Date.now()
    let url = ''
    try {
      const webApp = ctx.get('webApp')
      if (webApp?.getAdvertisedUrl) url = String(webApp.getAdvertisedUrl() || '')
    } catch {
      /* 没有 Web 运行时（纯 CLI）时忽略 */
    }
    const rows = Array.from(sessions.values())
    rows.sort((a, b) => {
      if (a.running !== b.running) return a.running ? -1 : 1
      return (b.updatedAt || 0) - (a.updatedAt || 0)
    })
    const payload = {
      ok: true,
      version: 2,
      updatedAt: now,
      pid: process.pid,
      url,
      sessionCount: rows.length,
      runningCount: rows.filter(row => row.running).length,
      clientPolls,
      lastClientPollAt,
      subscribers: subscribers.size,
      pendingSeq,
      pendingSessionId,
      sessions: rows,
    }
    const target = join(dir, 'state.json')
    const temp = join(dir, 'state.json.tmp')
    writeFileSync(temp, JSON.stringify(payload), 'utf8')
    renameSync(temp, target)
  } catch {
    /* 监控组件不该影响 DSH 本身 */
  }
}

function ensureWidget(logger) {
  if (process.platform !== 'win32') return
  try {
    if (!existsSync(VBS)) return
    if (existsSync(join(stateDir(), 'widget.disabled'))) return
    try {
      const age = Date.now() - statSync(join(stateDir(), 'widget.alive')).mtimeMs
      if (age < 25_000) return
    } catch {
      /* 没有心跳文件就尝试拉起 */
    }
    if (Date.now() - lastSpawn < 30_000) return
    lastSpawn = Date.now()
    const child = spawn('wscript.exe', [VBS], { detached: true, stdio: 'ignore', windowsHide: true })
    child.unref()
    logger?.info?.('system-hud: 桌面上没有监控组件，已经拉起来了')
  } catch (error) {
    logger?.warn?.(`system-hud: 拉起监控组件失败 ${error?.message || error}`)
  }
}

function broadcast(payload) {
  const line = `data: ${JSON.stringify(payload)}\n\n`
  for (const res of subscribers) {
    try {
      res.write(line)
    } catch {
      subscribers.delete(res)
    }
  }
}

export function apply(ctx) {
  const logger = ctx.logger ?? console
  const dir = ensureDir()
  const openPath = join(dir, 'open.json')
  try { rmSync(join(dir, 'widget.disabled'), { force: true }) } catch { /* ignore */ }
  try {
    const prev = JSON.parse(readFileSync(join(dir, 'state.json'), 'utf8'))
    const seq = Number(prev?.pendingSeq)
    if (Number.isFinite(seq) && seq > pendingSeq) pendingSeq = seq
  } catch { /* 第一次运行没有历史状态 */ }
  pendingSessionId = null

  const scheduleWrite = () => writeState(ctx)

  const refreshTimer = setInterval(() => {
    void refresh(ctx.get('sessionController'), logger)
  }, 15_000)
  refreshTimer.unref?.()
  void refresh(ctx.get('sessionController'), logger).then(scheduleWrite)

  const heartbeat = setInterval(() => {
    scheduleWrite()
    ensureWidget(logger)
  }, 2_000)
  heartbeat.unref?.()

  const openPoll = setInterval(() => {
    try {
      if (!existsSync(openPath)) return
      const text = readFileSync(openPath, 'utf8')
      rmSync(openPath, { force: true })
      const cmd = JSON.parse(text)
      const sessionId = String(cmd?.sessionId || '')
      if (!sessionId) return
      pendingSeq += 1
      pendingSessionId = sessionId
      pendingAt = Date.now()
      broadcast({ seq: pendingSeq, sessionId, at: pendingAt })
      const seqNow = pendingSeq
      const clearLater = setTimeout(() => {
        if (pendingSeq === seqNow && pendingSessionId === sessionId) {
          pendingSessionId = null
          scheduleWrite()
        }
      }, 2500)
      clearLater.unref?.()
      scheduleWrite()
      logger.info?.(`system-hud: 收到跳转请求 ${sessionId}`)
    } catch {
      try { rmSync(openPath, { force: true }) } catch { /* ignore */ }
    }
  }, 400)
  openPoll.unref?.()

  ctx.effect(() => () => {
    clearInterval(refreshTimer)
    clearInterval(heartbeat)
    clearInterval(openPoll)
  }, 'system-hud: timers')

  ctx.effect(() => ctx.on('api-session/added', summary => {
    upsert(summary)
    scheduleWrite()
  }), 'system-hud: added')

  ctx.effect(() => ctx.on('api-session/status', (sessionId, running) => {
    mergeStatus(sessionId, running === true)
    scheduleWrite()
  }), 'system-hud: status')

  ctx.effect(() => ctx.on('api-session/activity', (sessionId, updatedAt) => {
    const id = String(sessionId || '')
    const old = sessions.get(id)
    if (old) sessions.set(id, { ...old, updatedAt: Number(updatedAt) || Date.now() })
    scheduleWrite()
  }), 'system-hud: activity')

  ctx.effect(() => ctx.on('api-session/removed', sessionId => {
    sessions.delete(String(sessionId || ''))
    scheduleWrite()
  }), 'system-hud: removed')

  ctx.effect(() => ctx.on('session/event', (session, event) => {
    try {
      const id = String(session?.id || session?.header?.id || '')
      if (!id || !event || typeof event.type !== 'string') return
      const old = sessions.get(id) || { id, title: '', running: false, updatedAt: 0, cwd: null, origin: null }
      if (event.type === 'turn/start') {
        sessions.set(id, { ...old, running: true, updatedAt: Date.now() })
      } else if (event.type === 'turn/end') {
        sessions.set(id, { ...old, running: false, updatedAt: Date.now() })
      } else if (event.type === 'session/title' || event.type === 'session/title-changed') {
        const title = String(event.data?.title || '').trim()
        if (title) sessions.set(id, { ...old, title })
      }
    } catch {
      /* ignore */
    }
  }), 'system-hud: events')

  const webServer = ctx.get('webServer')
  if (webServer?.register) {
    ctx.effect(() => {
      const dispose = webServer.register({
        kind: 'exact',
        path: '/x-system-hud/events',
        handler(req, res) {
          res.writeHead(200, {
            'content-type': 'text/event-stream; charset=utf-8',
            'cache-control': 'no-store',
            connection: 'keep-alive',
          })
          res.write('retry: 2000\n\n')
          res.write(': connected\n\n')
          subscribers.add(res)
          clientPolls += 1
          lastClientPollAt = Date.now()
          const ping = setInterval(() => {
            lastClientPollAt = Date.now()
            try { res.write(': ping\n\n') } catch { /* ignore */ }
          }, 8_000)
          ping.unref?.()
          const cleanup = () => {
            clearInterval(ping)
            subscribers.delete(res)
          }
          req.on('close', cleanup)
          res.on('close', cleanup)
        },
      })
      return () => {
        dispose()
        for (const res of subscribers) {
          try { res.end() } catch { /* ignore */ }
        }
        subscribers.clear()
      }
    }, 'system-hud: events route')

    ctx.effect(() => webServer.register({
      kind: 'exact',
      path: '/x-system-hud/pending',
      handler(req, res) {
        lastClientPollAt = Date.now()
        const body = JSON.stringify({
          seq: pendingSeq,
          sessionId: pendingSessionId,
          at: pendingAt,
          now: Date.now(),
        })
        res.writeHead(200, {
          'content-type': 'application/json; charset=utf-8',
          'cache-control': 'no-store',
        })
        res.end(body)
      },
    }), 'system-hud: pending route')
  } else {
    logger.warn?.('system-hud: 没有 webServer，网页端跳转通道不可用')
  }

  ensureWidget(logger)
  scheduleWrite()
  logger.info?.('system-hud: 已启动，桌面监控数据在 ' + dir)
}
