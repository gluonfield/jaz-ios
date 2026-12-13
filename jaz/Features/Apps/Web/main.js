import { AppBridge, PostMessageTransport } from '@modelcontextprotocol/ext-apps/app-bridge'

// Hosts one MCP App for the iOS shell through the official AppBridge, as the
// desktop's MCPAppFrame does. Native code supplies the app's HTML, host
// context and entrypoint tool; the app's tool calls and links return to native
// code, which reaches the app's server through Jaz, so this page never holds a
// token.
const native = window.webkit.messageHandlers.jazApp

let current

// The host alone attests an opened file's path; a sidebar app has none, so an
// app's own openai/resource claim never passes.
async function callTool({ name, arguments: args, _meta }) {
  const request = { name, arguments: args, _meta: { ..._meta, 'openai/resource': undefined } }
  return JSON.parse(await native.postMessage({ type: 'callTool', request: JSON.stringify(request) }))
}

function close() {
  if (!current) return
  void current.bridge.close()
  current.frame.remove()
  current = undefined
}

async function open({ title, tool, url, replay, hostContext }) {
  close()
  const input = replay?.arguments ?? {}
  const frame = document.createElement('iframe')
  frame.title = title
  frame.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-forms allow-popups')
  frame.setAttribute('allow', 'clipboard-write')
  document.body.append(frame)
  const target = frame.contentWindow
  // A history replay must never execute the original tool again.
  const result = replay ? Promise.resolve(replay.result) : callTool({ name: tool, arguments: input }).catch((error) => ({
    content: [{ type: 'text', text: error.message }],
    isError: true,
  }))
  const capabilities = { openLinks: {}, serverTools: {}, logging: {} }
  if (replay) capabilities.message = { text: {} }
  const bridge = new AppBridge(null, { name: 'Jaz', version: '1' }, capabilities, { hostContext })
  bridge.onrequestdisplaymode = async () => ({ mode: hostContext.displayMode })
  if (replay) {
    bridge.onmessage = async ({ content }) => {
      const text = content.filter((item) => item.type === 'text').map((item) => item.text).join('\n\n').trim()
      if (!text || document.activeElement !== frame || !navigator.userActivation?.isActive) return { isError: true }
      await native.postMessage({ type: 'message', text })
      return {}
    }
  }
  bridge.oncalltool = (params) => callTool(params)
  bridge.onopenlink = async ({ url }) => {
    native.postMessage({ type: 'openLink', url })
    return {}
  }
  let explicitSize = false
  const resize = (height, explicit) => {
    if (!replay || !Number.isFinite(height) || height <= 0 || (explicitSize && !explicit)) return
    explicitSize = explicit
    native.postMessage({ type: 'size', height })
  }
  bridge.onsizechange = ({ height }) => resize(height, true)
  bridge.oninitialized = async () => {
    const modes = bridge.getAppCapabilities()?.availableDisplayModes
    if (modes && !modes.includes(hostContext.displayMode)) {
      native.postMessage({ type: 'unsupported' })
      return
    }
    try {
      await bridge.sendToolInput({ arguments: input })
      const value = await result
      if (current?.bridge !== bridge) return
      if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Missing result')
      await bridge.sendToolResult({ content: [], ...value })
    } catch {
      if (current?.bridge === bridge) native.postMessage({ type: 'failed' })
      return
    }
    // The app themes itself as it initializes; two frames let that paint land.
    requestAnimationFrame(() => requestAnimationFrame(() => {
      if (current?.bridge !== bridge) return
      frame.classList.add('ready')
      native.postMessage({ type: 'ready' })
    }))
  }
  current = { frame, bridge, hostContext, resize }
  // Listen before the document loads so the app's first ui/initialize lands.
  await bridge.connect(new PostMessageTransport(target, target))
  if (current?.bridge !== bridge) return
  frame.src = url
}

window.addEventListener('message', ({ source, data }) => {
  if (!current || source !== current.frame.contentWindow || data?.jsonrpc !== '2.0') return
  if (data.method === 'jaz/intrinsic-height') current.resize(data.params?.height, false)
  if (data.method === 'jaz/widget-error') native.postMessage({ type: 'failed' })
})

function setHostContext(hostContext) {
  if (!current) return
  current.hostContext = hostContext
  current.bridge.setHostContext(hostContext)
}

// A deep link reaches an app without Jaz navigation as OpenAI's one-shot
// openai/deepLink context, the way the desktop delivers it.
function deepLink(path) {
  if (!current) return
  current.bridge.setHostContext({ ...current.hostContext, 'openai/deepLink': { url: path } })
  current.bridge.setHostContext({ ...current.hostContext, 'openai/deepLink': undefined })
}

window.jazAppHost = { open, close, setHostContext, deepLink }
native.postMessage({ type: 'loaded' })
