/// The document that shows one MCP App. The text is `mcp-app-host.html` of
/// quantum-box/tachyon-apps (apps/platform-ui/src/features/mcp-app), which is also the
/// Android app's asset: change it there, then copy it. A test compares the copies here.
enum McpAppHost {
    static let placeholder = "__MCP_APP_CONFIG__"
    static let html = #"""
<!doctype html>
<!--
  Shows one MCP App (io.modelcontextprotocol/ui, 2026-01-26) and answers its
  page. The same file is used by platform-ui and by the Mac, iPhone and
  Android apps of quantum-box/tachyon-ai (apps/tachyon/Shared and
  apps/tachyon-android/app/src/main/assets): change it here, then copy it.

  The screen that shows this file puts JSON in the "config" script below, whose
  "<" are written \u003c:
    { token, html, csp, arguments, result, theme, platform, locale, timeZone,
      variables, hostVersion }
  and answers what it is sent: { token, type, id, ... } with type "ready",
  "size" (height), "call" (tool, arguments), "read" (uri), "link" (url) or
  "message" (text). Answers and changes of the theme come back through
  mcpAppReceive({ id, result } | { id, error } | { theme, variables }).

  Two frames keep the page in. This document only lets its frame stay where
  it is or go to a frame origin the app declared, which the page's own policy
  cannot do for itself. The page runs in the frame without an origin, so it
  has no cookies, storage or access to this document.
-->
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
  html, body { margin: 0; background: transparent; overflow: hidden; }
  iframe { display: block; width: 100%; height: 160px; border: 0; background: transparent; }
</style>
</head>
<body>
<script id="config" type="application/json">__MCP_APP_CONFIG__</script>
<script>
(() => {
  'use strict'
  const config = JSON.parse(document.getElementById('config').textContent)
  document.getElementById('config').remove()

  const PROTOCOL = '2026-01-26'
  const MIN_HEIGHT = 40
  const MAX_HEIGHT = 720
  const ORIGIN = /^(https|wss):\/\/(\*\.)?[a-z0-9-]+(\.[a-z0-9-]+)+(:\d{1,5})?$/i

  const csp = config.csp || {}
  const origins = name =>
    (Array.isArray(csp[name]) ? csp[name] : []).filter(
      origin => typeof origin === 'string' && ORIGIN.test(origin),
    )
  const list = (...sources) => sources.flat().join(' ')
  const orNone = sources => (sources.length ? sources.join(' ') : "'none'")
  const connect = origins('connect_domains')
  const resource = origins('resource_domains')
  const frames = origins('frame_domains')
  const bases = origins('base_uri_domains')

  // Inherited by the page's frame too, so it says nothing of the rest.
  const outer = document.createElement('meta')
  outer.httpEquiv = 'Content-Security-Policy'
  outer.content = `frame-src ${orNone(frames)}; form-action 'none'`
  document.head.append(outer)

  const policy = [
    "default-src 'none'",
    `script-src ${list("'unsafe-inline'", "'unsafe-eval'", "'wasm-unsafe-eval'", 'blob:', resource)}`,
    `style-src ${list("'unsafe-inline'", resource)}`,
    `img-src ${list('data:', 'blob:', resource)}`,
    `font-src ${list('data:', resource)}`,
    `media-src ${list('data:', 'blob:', resource)}`,
    `worker-src ${list('blob:', resource)}`,
    `connect-src ${orNone(connect)}`,
    `frame-src ${orNone(frames)}`,
    "object-src 'none'",
    "form-action 'none'",
    `base-uri ${orNone(bases)}`,
  ].join('; ')

  const post = message => {
    const sent = { ...message, token: config.token }
    const apple = window.webkit?.messageHandlers?.mcpApp
    if (apple) apple.postMessage(JSON.stringify(sent))
    else if (window.TachyonMcpApp) window.TachyonMcpApp.postMessage(JSON.stringify(sent))
    else window.parent.postMessage({ mcpApp: sent }, '*')
  }

  const frame = document.createElement('iframe')
  frame.title = 'MCP App'
  frame.setAttribute('sandbox', 'allow-scripts allow-forms')
  frame.setAttribute('referrerpolicy', 'no-referrer')
  frame.srcdoc = `<meta http-equiv="Content-Security-Policy" content="${policy}">${config.html}`

  const toPage = message =>
    frame.contentWindow?.postMessage({ jsonrpc: '2.0', ...message }, '*')
  const context = () => ({
    theme: config.theme,
    styles: { variables: config.variables || {} },
    displayMode: 'inline',
    availableDisplayModes: ['inline'],
    containerDimensions: {
      maxWidth: document.documentElement.clientWidth,
      maxHeight: MAX_HEIGHT,
    },
    locale: config.locale,
    timeZone: config.timeZone,
    userAgent: `tachyon-ai/${config.hostVersion || '1'}`,
    platform: config.platform,
  })

  const waiting = new Map()
  let asked = 0
  const ask = (pageId, type, fields) => {
    const id = `m${++asked}`
    waiting.set(id, pageId)
    post({ type, id, ...fields })
  }

  const textOf = content =>
    (Array.isArray(content) ? content : [content])
      .filter(part => part?.type === 'text' && typeof part.text === 'string')
      .map(part => part.text)
      .join('\n')

  let started = false
  const requests = {
    'ui/initialize': id =>
      toPage({
        id,
        result: {
          protocolVersion: PROTOCOL,
          hostInfo: { name: 'tachyon-ai', version: config.hostVersion || '1' },
          hostCapabilities: {
            openLinks: {},
            serverTools: {},
            serverResources: {},
            logging: {},
            message: { text: {} },
            sandbox: {
              csp: {
                connectDomains: connect,
                resourceDomains: resource,
                frameDomains: frames,
                baseUriDomains: bases,
              },
            },
          },
          hostContext: context(),
        },
      }),
    ping: id => toPage({ id, result: {} }),
    'ui/request-display-mode': id => toPage({ id, result: { mode: 'inline' } }),
    'tools/call': (id, params) =>
      ask(id, 'call', {
        tool: String(params.name ?? ''),
        arguments: params.arguments ?? {},
      }),
    'resources/read': (id, params) => ask(id, 'read', { uri: String(params.uri ?? '') }),
    'ui/open-link': (id, params) => {
      const url = String(params.url ?? '')
      if (/^https:\/\//i.test(url)) ask(id, 'link', { url })
      else toPage({ id, error: { code: -32602, message: 'Only https links are opened' } })
    },
    'ui/message': (id, params) => {
      const text = textOf(params.content).trim()
      if (text) ask(id, 'message', { text: text.slice(0, 8000) })
      else toPage({ id, error: { code: -32602, message: 'Invalid message format' } })
    },
  }
  const notifications = {
    'ui/notifications/initialized': () => {
      if (started) return
      started = true
      toPage({
        method: 'ui/notifications/tool-input',
        params: { arguments: config.arguments ?? {} },
      })
      toPage({ method: 'ui/notifications/tool-result', params: config.result ?? {} })
      post({ type: 'ready' })
    },
    'ui/notifications/size-changed': params => resize(Number(params.height)),
  }

  let height = 0
  const resize = wanted => {
    if (!Number.isFinite(wanted) || wanted <= 0) return
    const next = Math.ceil(Math.min(MAX_HEIGHT, Math.max(MIN_HEIGHT, wanted)))
    if (next === height) return
    height = next
    frame.style.height = `${next}px`
    post({ type: 'size', height: next })
  }

  window.mcpAppReceive = message => {
    if (message?.theme) {
      config.theme = message.theme
      config.variables = message.variables || config.variables
      toPage({ method: 'ui/notifications/host-context-changed', params: context() })
      return
    }
    if (!waiting.has(message?.id)) return
    const id = waiting.get(message.id)
    waiting.delete(message.id)
    if (message.error) {
      toPage({ id, error: { code: -32000, message: String(message.error) } })
    } else {
      toPage({ id, result: message.result ?? {} })
    }
  }

  window.addEventListener('message', event => {
    const message = event.data
    if (event.source === frame.contentWindow) {
      if (message?.jsonrpc !== '2.0' || typeof message.method !== 'string') return
      const params = message.params ?? {}
      if (message.id === undefined || message.id === null) {
        if (Object.hasOwn(notifications, message.method)) notifications[message.method](params)
      } else if (Object.hasOwn(requests, message.method)) {
        requests[message.method](message.id, params)
      } else {
        toPage({ id: message.id, error: { code: -32601, message: 'Method not found' } })
      }
    } else if (event.source === window.parent && window.parent !== window) {
      if (message?.mcpApp?.token === config.token) window.mcpAppReceive(message.mcpApp)
    }
  })

  document.body.append(frame)
})()
</script>
</body>
</html>

"""#
}
