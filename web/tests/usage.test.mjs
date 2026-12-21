import test from 'node:test'
import assert from 'node:assert/strict'
import { usageByLine, usageReports } from '../src/usage.ts'

test('China month boundary and mixed units', () => {
  const now = Date.parse('2026-12-01T00:00:00+08:00')
  const sms = {sender: '10086', received_at: now/1000, body: '余额-10元，本月产生话费50元，通用流量共2GB，剩余512MB'}
  const reports = usageReports([sms], now)
  assert.equal(reports.data.left, '0.50')
  assert.equal(reports.bill.balance, '-10')
  assert.equal(reports.bill.spent, '50')
  assert.equal(usageReports([sms], now - 1).bill, undefined)
  assert.equal(usageReports([sms, {...sms, received_at: now/1000+1, body: '通用流量共2GB，剩余3GB'}], now).data, undefined)
})

test('usageByLine parses both China Mobile (10086) and China Telecom (10001) multi-line reports', () => {
  const now = Date.parse('2026-12-18T12:00:00+08:00')
  const ts = Math.floor(now / 1000)
  const msgs = [
    {
      id: 8,
      sender: '10086',
      sim_slot: '1001',
      received_at: ts,
      body: '【流量查询】您本月国内通用流量共630GB，剩余382.73GB。',
    },
    {
      id: 9,
      sender: '10001',
      sim_slot: '2002',
      received_at: ts,
      body: [
        '尊敬的用户，套餐内免费量使用情况为：',
        '1、国内上网含5GB（群组共享）共5120.0MB，已用0.0MB；',
        '2、国内上网含5GB（群组共享）（上月结转）共5120.0MB，已用0.0MB；',
        '3、国内上网含25GB《可选包》（赠送免费量）共25.0GB，已用2.29GB；',
        '4、定向流量国内上网含30GB共30720.0MB，已用1.36MB；',
      ].join('\n'),
    },
    {
      id: 10,
      sender: '10001',
      sim_slot: '2002',
      received_at: ts + 10,
      body: '尊敬的客户,截止2026年12月18日00时15分您的当前账户余额是6.26元。[中国电信]',
    },
  ]
  const lines = usageByLine(msgs, now)
  assert.equal(lines.length, 2)
  assert.equal(lines[0].tail, '1001')
  assert.equal(lines[0].data.left, '382.73')
  assert.equal(lines[1].tail, '2002')
  assert.equal(lines[1].data.total, '35.00')
  assert.equal(lines[1].data.used, '2.29')
  assert.equal(lines[1].data.left, '32.71')
  assert.equal(lines[1].bill.balance, '6.26')
})
