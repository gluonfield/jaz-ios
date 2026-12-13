import { AppBridge } from '@modelcontextprotocol/ext-apps/app-bridge'
import { CallToolResultSchema, JSONRPCMessageSchema } from '@modelcontextprotocol/core'
import { z } from 'zod'

const native = window.webkit.messageHandlers.jazApp
let current

// A frame keeps its WindowProxy across navigations. Bind both directions to
// the single-use WKURLSchemeHandler origin as well as the source window.
function widgetTransport(frame, url) {
  const target = frame.contentWindow
  const { protocol, host } = new URL(url)
  const origin = protocol + '//' + host
  let initialized = false
  const receive = (event) => {
    if (event.source !== target || event.origin !== origin) return
    const message = JSONRPCMessageSchema.safeParse(event.data)
    if (!message.success) return
    if (message.data.method === 'ui/initialize') {
      if (initialized) return
      initialized = true
    }
    transport.onmessage?.(message.data)
  }
  const transport = {
    async start() {
      window.addEventListener('message', receive)
      frame.src = url
    },
    async send(message) {
      target.postMessage(message, origin)
    },
    async close() {
      window.removeEventListener('message', receive)
      transport.onclose?.()
    },
  }
  return transport
}

function close() {
  if (!current) return
  void current.bridge.close()
  current.frame.remove()
  current = undefined
}

async function open({ title, tool, url, replay, hostContext }) {
  close()
  const frame = document.createElement('iframe')
  frame.title = title
  frame.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-forms allow-popups')
  frame.setAttribute('allow', 'clipboard-write')
  document.body.append(frame)
  const post = (type, fields) => native.postMessage({ type, widget: url, ...fields })
  const interacting = () => document.activeElement === frame && navigator.userActivation?.isActive
  const capabilities = { openLinks: {}, serverTools: {}, logging: {} }
  if (replay) capabilities.message = { text: {} }
  const bridge = new AppBridge(null, { name: 'Jaz', version: '1' }, capabilities, { hostContext })
  current = { frame, bridge, hostContext }
  bridge.onrequestdisplaymode = async () => ({ mode: hostContext.displayMode })
  if (replay) {
    bridge.onmessage = async ({ content }) => {
      const text = content.filter((item) => item.type === 'text').map((item) => item.text).join('\n\n').trim()
      if (!text || !interacting()) return { isError: true }
      await post('message', { text })
      return {}
    }
  }
  bridge.onopenlink = async ({ url }) => {
    if (!interacting()) return { isError: true }
    await post('openLink', { url })
    return {}
  }
  // Only Jaz can attest an opened file. Neither inline nor sidebar apps open one.
  const callTool = async ({ name, arguments: args, _meta }) => {
    const request = { name, arguments: args, _meta: { ..._meta, 'openai/resource': undefined } }
    return JSON.parse(await post('callTool', { request: JSON.stringify(request) }))
  }
  bridge.oncalltool = callTool
  let reported = false
  bridge.onsizechange = ({ height }) => {
    if (!replay || !Number.isFinite(height) || height <= 0) return
    reported = true
    post('size', { height })
  }
  bridge.setNotificationHandler('jaz/intrinsic-height', { params: z.object({ height: z.number().positive() }) }, ({ height }) => {
    if (replay && !reported) post('size', { height })
  })
  bridge.setNotificationHandler('jaz/widget-error', { params: z.object({ message: z.string() }) }, () => post('failed'))

  // Never call the entrypoint again when replaying an invocation.
  const input = replay?.arguments ?? {}
  const result = replay ? replay.result : callTool({ name: tool, arguments: input }).catch((error) => ({
    content: [{ type: 'text', text: error.message }],
    isError: true,
  }))
  let delivered = false
  bridge.oninitialized = async () => {
    if (delivered || current?.bridge !== bridge) return
    delivered = true
    const modes = bridge.getAppCapabilities()?.availableDisplayModes
    if (modes && !modes.includes(hostContext.displayMode)) return post('unsupported')
    try {
      await bridge.sendToolInput({ arguments: input })
      const value = await result
      if (current?.bridge !== bridge) return
      await bridge.sendToolResult(CallToolResultSchema.parse(value))
    } catch {
      if (current?.bridge === bridge) post('failed')
      return
    }
    // Let the host theme paint before revealing the frame.
    requestAnimationFrame(() => requestAnimationFrame(() => {
      if (current?.bridge !== bridge) return
      frame.classList.add('ready')
      post('ready')
    }))
  }
  await bridge.connect(widgetTransport(frame, url))
}

function setHostContext(hostContext) {
  if (!current) return
  current.hostContext = hostContext
  current.bridge.setHostContext(hostContext)
}

function deepLink(path) {
  if (!current) return
  current.bridge.setHostContext({ ...current.hostContext, 'openai/deepLink': { url: path } })
  current.bridge.setHostContext({ ...current.hostContext, 'openai/deepLink': undefined })
}

window.jazAppHost = { open, close, setHostContext, deepLink }
native.postMessage({ type: 'loaded' })
