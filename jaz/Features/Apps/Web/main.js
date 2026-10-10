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

async function open({ title, tool, html, hostContext }) {
  close()
  const input = {}
  const frame = document.createElement('iframe')
  frame.title = title
  frame.setAttribute('sandbox', 'allow-scripts allow-forms allow-popups')
  frame.setAttribute('allow', 'clipboard-write')
  document.body.append(frame)
  const target = frame.contentWindow
  // The entrypoint opens by calling its tool with {}; the app gets that input
  // and result once it initializes.
  const result = callTool({ name: tool, arguments: input }).catch((error) => ({
    content: [{ type: 'text', text: error.message }],
    isError: true,
  }))
  const bridge = new AppBridge(null, { name: 'Jaz', version: '1' }, { openLinks: {}, serverTools: {}, logging: {} }, { hostContext })
  bridge.oncalltool = (params) => callTool(params)
  bridge.onopenlink = async ({ url }) => {
    native.postMessage({ type: 'openLink', url })
    return {}
  }
  bridge.oninitialized = () => {
    const modes = bridge.getAppCapabilities()?.availableDisplayModes
    if (modes && !modes.includes('fullscreen')) {
      native.postMessage({ type: 'unsupported' })
      return
    }
    void bridge.sendToolInput({ arguments: input })
    void result.then((value) => bridge.sendToolResult(value))
    // The app themes itself as it initializes; two frames let that paint land.
    requestAnimationFrame(() => requestAnimationFrame(() => {
      frame.classList.add('ready')
      native.postMessage({ type: 'ready' })
    }))
  }
  current = { frame, bridge, hostContext }
  // Listen before the document loads so the app's first ui/initialize lands.
  await bridge.connect(new PostMessageTransport(target, target))
  if (current?.bridge !== bridge) return
  frame.srcdoc = html
}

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
