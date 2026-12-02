window.__ModuleLoader__.load({
  id: 'dsh-system-hud',
  factory(require) {
    return {
      inject: [],
      apply(ctx) {
        let source = null
        let stopped = false
        let retry = null

        const open = sessionId => {
          try {
            const ui = ctx.get('uiWorkspace')
            if (ui && typeof ui.openSession === 'function') {
              ui.openSession(sessionId)
              return
            }
            console.warn('system-hud: uiWorkspace 不可用，无法跳转')
          } catch (error) {
            console.warn('system-hud: 跳转失败', error)
          }
        }

        const connect = () => {
          if (stopped) return
          try {
            source = new EventSource('/x-system-hud/events')
            source.onmessage = event => {
              try {
                const data = JSON.parse(event.data)
                if (data && data.sessionId) open(String(data.sessionId))
              } catch {
                /* 忽略格式不对的事件 */
              }
            }
            source.onerror = () => {
              try { source.close() } catch { /* ignore */ }
              source = null
              if (!stopped) retry = setTimeout(connect, 3000)
            }
          } catch {
            if (!stopped) retry = setTimeout(connect, 3000)
          }
        }

        connect()
        ctx.effect(() => () => {
          stopped = true
          if (retry !== null) clearTimeout(retry)
          if (source) {
            try { source.close() } catch { /* ignore */ }
          }
        }, 'system-hud: sse')
      },
    }
  },
})
