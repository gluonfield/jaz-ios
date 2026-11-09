package handoff

import "html/template"

var approvalPage = template.Must(template.New("approval").Parse(`<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Connect Jaz</title><style>:root{color-scheme:light dark}body{font:17px/1.6 system-ui;max-width:30rem;margin:12vh auto;padding:1.5rem}h1{font-size:1.6rem}button{font:inherit;padding:.7rem 1.2rem;cursor:pointer}</style><h1>Connect Jaz to {{.Host}}?</h1><p>Allow the Jaz app to use this Teleport application session. Your password and passkeys stay in the browser.</p><form method="post" action="/_jaz/teleport/authorize"><input type="hidden" name="state" value="{{.State}}"><input type="hidden" name="code_challenge" value="{{.Challenge}}"><input type="hidden" name="csrf" value="{{.CSRF}}"><button type="submit">Connect Jaz</button></form><p>To cancel, close this browser window.</p></html>`))
