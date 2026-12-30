import {readFileSync, mkdirSync, writeFileSync} from 'node:fs'
import {createHash} from 'node:crypto'
import {execFileSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {join} from 'node:path'
const root = fileURLToPath(new URL('../',import.meta.url))
const read = name => readFileSync(join(root,'scripts/lab',name),'utf8').replaceAll('\r\n','\n')
const git = (...args) => execFileSync('git',args,{cwd:root,encoding:'utf8'}).trim()
const head = git('rev-parse','HEAD')
const revision = head.slice(0,10) + (git('status','--porcelain') ? '+dirty' : '')
const version = readFileSync(join(root,'moon.mod'),'utf8').match(/version\s*=\s*"(.*?)"/)[1]
const wasm = readFileSync(join(root,'_build/wasm-gc/release/build/cmd/bridge/bridge.wasm'))
const hash = data => createHash('sha256').update(data)
const code = "'use strict';\n" + read('engine.mjs').replace(/^export function /gm,'function ') +
  '\n' + read('app.js').replace('// WAIT_PANEL', () => read('wait.js')) +
  '\n' + read('workbench.js')
const finalCode = code.replace('__BINARY__',wasm.toString('base64'))
if (/<\/script/i.test(finalCode)) throw Error('Embedded script must not contain closing script tags')
const html = read('index.html')
  .replace('</style>',read('wait.css')+read('workbench.css')+'</style>')
  .replace('</main>',read('wait.html')+read('workbench.html')+'</main>')
  .replace('__VERSION__','v'+version).replace('__COMMIT__',revision)
  .replace('__HASH__',hash(finalCode).digest('base64')).replace('__CODE__',()=>finalCode)
const dest = join(root,'_build/lab')
mkdirSync(dest,{recursive:true})
writeFileSync(join(dest,'TrajectLint.html'),html)
console.log(JSON.stringify({revision,version,wasm_bytes:wasm.length,html_bytes:Buffer.byteLength(html),
  html_sha256:hash(html).digest('hex'),wasm_sha256:hash(wasm).digest('hex')}))
writeFileSync(join(dest,'LICENSE'),readFileSync(join(root,'LICENSE')))
