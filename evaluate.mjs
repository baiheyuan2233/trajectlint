// First batch is development data. The holdout was added after rule changes.
import {redact} from './_build/js/debug/build/cmd/bridge/bridge.js'
const development = {
  ip: [
    ['source=10.0.1.23','10.0.1.23'],['远端 172.30.42.3','172.30.42.3'],
    ['http://198.51.100.14:43','198.51.100.14'],['dst: 192.0.2.49','192.0.2.49'],
    ['v2.0.4.8'],['release 11.2.3.4'],['Section 7.4.3.9'],['build 12.2.0.1'],['999.10.0.3']
  ],
  email: [
    ['cc=case+lab@internal.test','case+lab@internal.test'],['<name@research.invalid>','name@research.invalid'],
    ['问 user_12@corp.test。','user_12@corp.test'],['root@a.b.test','root@a.b.test'],
    ['docs@example.org'],['spec@w3.org','spec@w3.org'],['owner@ietf.org','owner@ietf.org'],
    ['https://ietf.org/rfc/rfc9110.txt'],['https://www.w3.org/TR/'],['npm @types/node']
  ],
  path: [
    ['/Users/lin/notes.txt','lin/notes.txt'],['D:/Users/liu/temp.zip','liu/temp.zip'],
    ['"/home/tan/Project A/report"','tan/Project A/report'],['E:\\Users\\wu\\draft','wu\\draft'],
    ['GET /help/overview'],['/usr/share/doc'],['C:/Program Files/sdk'],['https://docs.test/home/start']
  ],
  secret: [
    ['gho_abcDEF01234','abcDEF01234'],['authorization: bearer F0o.x.y','F0o.x.y'],
    ['-----BEGIN EC PRIVATE KEY-----\nabc1234\n-----END EC PRIVATE KEY-----','abc1234'],
    ['?access_token=demo9988','demo9988'],['X-API-Key: Dummy9988','Dummy9988'],
    ['task-runner'],['sk-learn tutorial'],['header Authorization'],['BEGIN PUBLIC KEY']
  ]
}
const holdout = {
  ip: [
    ['from 192.0.2.122:9010','192.0.2.122'],['主机=172.22.7.77','172.22.7.77'],
    ['host 10.33.0.42','10.33.0.42'],['dst(198.51.100.201)','198.51.100.201'],
    ['version 7.0.3.8'],['Clause 9.1.2.4'],['2.5.29.37.0'],['v8.2.0.9']
  ],
  email: [
    ['reply: nina@unit.invalid','nina@unit.invalid'],['qa+alice@lab.one.test','qa+alice@lab.one.test'],
    ['runner@node.local','runner@node.local'],['邮件 t_x@a.invalid','t_x@a.invalid'],
    ['person@team.w3.org','person@team.w3.org'],['owner@example.com'],['@code/demo'],['team@IETF.ORG','team@IETF.ORG'],
    ['https://ietf.org/rfc/rfc9110.txt'],['https://www.w3.org/TR/']
  ],
  path: [
    ['P:\\Users\\lily\\output.csv','lily\\output.csv'],['"/Users/A B/source.log"','A B/source.log'],
    ['input=/home/zhou/new.csv','zhou/new.csv'],['M:/Users/Tim/private','Tim/private'],
    ['/opt/tools/bin'],['https://site.invalid/home/faq'],['doc/users/list'],['/var/tmp/trace']
  ],
  secret: [
    ['API-Key: T0y1234','T0y1234'],['ghu_FakeDemo82','FakeDemo82'],
    ['Bearer\tDummy009','Dummy009'],['-----BEGIN RSA PRIVATE KEY-----\r\nDATA992\r\n-----END RSA PRIVATE KEY-----','DATA992'],
    ['API key documentation'],['disk-usage'],['-----BEGIN CERTIFICATE-----'],['refresh tokens']
  ]
}
const sets = process.argv.includes('--dev') ? development : holdout
const baseline = text => text.replace(/\b(?:\d{1,3}\.){3}\d{1,3}\b|[\w.+-]+@[\w.-]+|(?:[a-z]:[\\/]users[\\/]|\/home\/|\/users\/)\S+|(?:sk-|ghp_|bearer |api_key=)\S+/gi,'*')
for (const [name,fn] of Object.entries({baseline,trajectlint:redact})) {
  const totals = {positive:0,negative:0,miss:0,residual:0,damage:0}
  for (const [group,rows] of Object.entries(sets)) {
    const counts = {positive:0,negative:0,miss:0,residual:0,damage:0}
    for (const [input,marker] of rows) {
      const output = fn(input)
      if (marker) {
        counts.positive++
        if (output===input) counts.miss++
        if (output.includes(marker)) counts.residual++
      } else {
        counts.negative++
        if (input!==output) counts.damage++
      }
    }
    console.log(name,group,JSON.stringify(counts))
    for (const key in totals) totals[key]+=counts[key]
  }
  console.log(name,'total',JSON.stringify(totals))
}
