// Makes privacy-cases.json: random small notes full of tags, with what the
// notes MCP (apps/notes-mcp/src/projection.ts) shows of each. The Swift port
// may show less, never more. Run after a change of the MCP's rules, from a
// checkout with node_modules:
//   node apps/ios/Tools/ai-call/tests/privacy-cases.mjs [count] [seed]
// TYPE_MODULES=… names a node_modules folder elsewhere.
import { createRequire } from 'node:module'
import { writeFileSync, mkdtempSync, rmSync } from 'node:fs'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { join, dirname } from 'node:path'
import { tmpdir } from 'node:os'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '../../../../..')
const modules = process.env.TYPE_MODULES ?? join(repo, 'node_modules')
const require = createRequire(join(modules, 'x.js'))
const folder = mkdtempSync(join(tmpdir(), 'privacy-'))
await require('esbuild').build({
  entryPoints: [join(repo, 'apps/notes-mcp/src/projection.ts')], outfile: join(folder, 'projection.mjs'),
  bundle: true, platform: 'node', format: 'esm', nodePaths: [modules],
  plugins: [{ name: 'workspace', setup(build) {
    build.onResolve({ filter: /^@typenotes\// }, ({ path }) => {
      const [, name, ...rest] = path.split('/')
      return { path: join(repo, 'packages', name, 'src', rest.join('/') + '.ts') }
    })
    build.onResolve({ filter: /^jsdom$/ }, () => ({ path: pathToFileURL(require.resolve('jsdom')).href, external: true }))
  } }],
})
const { projectNote } = await import(pathToFileURL(join(folder, 'projection.mjs')).href)
rmSync(folder, { recursive: true })

const count = Number(process.argv[2] ?? 400)
let seed = Number(process.argv[3] ?? 7)
const random = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff
const pick = list => list[Math.floor(random() * list.length)]
let number = 0
const word = () => `w${number++}z`
const tags = ['#skip-ai', '#SKIP-AI', '#work', '#work #skip-ai', '#skip-ai #work', '#a k=v', '#skip-ai k="a b"', 'k=v', '#дом']
const piece = () => pick([
  () => word(), () => `${word()} ${word()}`, () => `[${word()}]{${pick(tags)}}`,
  () => `[${word()} [${word()}]{${pick(tags)}} ${word()}]{${pick(tags)}}`, () => `[${word()}](http://x.y)`,
  () => `**${word()}**`, () => '`' + word() + '`', () => `\\[${word()}\\]{${pick(tags)}}`, () => `[${word()}`,
  () => `${word()}]`, () => `mid ${pick(tags)} ${word()}`, () => `]{${pick(tags)}}`, () => `<!-- ${word()} -->`,
])()
const text = () => Array.from({ length: 1 + Math.floor(random() * 3) }, piece).join(' ')
const line = () => pick([
  text, text, () => '', () => '', () => `${pick(tags)} ${text()}`, () => `${pick(tags)} ${text()}`,
  () => `::: ${pick(tags)}`, () => `:::${pick(tags)}`, () => `:::: ${pick(tags)}`, () => ':::', () => ':::', () => '::::',
  () => '```', () => '~~~', () => '```js', () => `# ${text()}`, () => '---', () => `<div>${word()}`, () => '</div>',
  () => `| ${word()} | ${text()} |`, () => '===',
])()
const prefix = () => random() < 0.65 ? '' : pick(['- ', '  ', '> ', '1. ', '    ', '- - ', '> - ', '- [ ] ', ' ', '\t', '2) ', '- > '])
const cases = []
while (cases.length < count) {
  number = 0
  const flat = random() < 0.4
  const raw = Array.from({ length: 2 + Math.floor(random() * 9) }, () => (flat ? '' : prefix()) + line()).join('\n')
  if (!/skip-ai/i.test(raw)) continue
  let mcp = null
  try { mcp = projectNote(raw) } catch {}
  cases.push({ raw, mcp: mcp === null ? null : [...new Set(mcp.match(/w\d+z/g) ?? [])] })
}
writeFileSync(join(here, 'privacy-cases.json'), '[\n' + cases.map(c => JSON.stringify(c)).join(',\n') + '\n]\n')
console.log(`${cases.length} cases, ${cases.filter(c => c.mcp === null).length} withheld by the MCP`)
