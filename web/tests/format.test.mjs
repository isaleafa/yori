import test from 'node:test'
import assert from 'node:assert/strict'
import {
  displaySender,
  extractPickupInfo,
  extractSignature,
  extractVerificationCode,
  isCallReminder,
  isCarrierServiceMessage,
  splitBodyWithLinks,
} from '../src/format.ts'

test('extractPickupInfo handles real SF/Yixiaoge, HiveBox, Cainiao and ignores non-pickup notices', () => {
  const sf1 = extractPickupInfo(
    '【驿小哥】您好，您的顺丰快递5907已到海思路999号华东理工顺丰合作点，可凭76-2-2016到店上海领取',
  )
  assert.equal(sf1?.code, '76-2-2016')
  assert.equal(sf1?.carrier, '顺丰')
  assert.equal(sf1?.station, '驿小哥')
  assert.equal(sf1?.place, '海思路999号华东理工顺丰合作点')

  const sf2 = extractPickupInfo(
    '【驿小哥】您好，您的顺丰快递8037已到海思路999号华东理工顺丰合作点，可凭87-3-3239到店上海领取',
  )
  assert.equal(sf2?.code, '87-3-3239')

  const hivebox = extractPickupInfo('【丰巢】您的中通包裹已存入丰巢柜，取件码629184，请尽快取件')
  assert.equal(hivebox?.code, '629184')
  assert.equal(hivebox?.carrier, '中通')

  const cainiao = extractPickupInfo('【菜鸟驿站】您的韵达包裹已到达宿舍菜鸟驿站，凭码A-12-304取件')
  assert.equal(cainiao?.code, 'A-12-304')
  assert.equal(cainiao?.carrier, '韵达')

  const zto = extractPickupInfo('【中通快递】凭38-3-5113到阳光花园菜鸟驿站取尾号1001包裹')
  assert.equal(zto?.code, '38-3-5113')
  assert.equal(zto?.carrier, '中通')
  assert.equal(zto?.place, '阳光花园菜鸟驿站')

  const exam = extractPickupInfo(
    '【华东理工大学】研究生招生考试监考老师，您好！请务必今天下午4点准时到考务室（四教102）参加考区培训',
  )
  assert.equal(exam, null)

  const ems = extractPickupInfo(
    '【中国邮政速递物流】感谢您的耐心等待，您受理编号为FX2026120807121的出入境证件已制作完毕，将由邮政寄出',
  )
  assert.equal(ems, null)
})

test('extractSignature and displaySender clean long 106/11-digit senders', () => {
  const body = '【驿小哥】您好，您的顺丰快递5907已到'
  assert.equal(extractSignature(body), '驿小哥')
  assert.equal(displaySender('106942200288720', body), '驿小哥')
  assert.equal(displaySender('+8618916933549', body), '驿小哥')
  assert.equal(displaySender('10086', '【中国移动】流量提醒'), '10086')
})

test('extractVerificationCode handles Google G- prefix, CMCC 验证密码, Apple, and rejects non-OTP notices', () => {
  assert.equal(extractVerificationCode('【谷歌信息技术】G-878010 是您的 Google 验证码。请勿与任何人分享此码。'), '878010')
  assert.equal(extractVerificationCode('【中国移动】(验证密码)282565。尊敬的客户，您好！'), '282565')
  assert.equal(extractVerificationCode('【瑞幸咖啡】验证码 ：486884，2分钟后即失效'), '486884')
  assert.equal(extractVerificationCode("【APPLE】Your Apple Account Code is: 834680. Don't share it."), '834680')
  assert.equal(extractVerificationCode('【某银行】您的动态密码为 918273，5分钟内有效'), '918273')
  assert.equal(extractVerificationCode('【华东理工大学】用户09665由于当前账号会话异常，将被冻结：2026-12-18 10:59:25'), null)
  assert.equal(extractVerificationCode('【驿小哥】您好，您的顺丰快递5907已到，可凭76-2-2016领取'), null)
})

test('isCallReminder and isCarrierServiceMessage classify accurately', () => {
  assert.equal(isCallReminder('通讯录名：未知号码\n通话类型：未接来电'), true)
  assert.equal(isCallReminder('通讯录名：自己\n通话类型：来电提醒'), true)
  assert.equal(isCallReminder('普通短信内容'), false)

  assert.equal(isCarrierServiceMessage('10086', '【流量查询】共100.1GB'), true)
  assert.equal(isCarrierServiceMessage('10001', '当前账户余额是6.16元'), true)
  assert.equal(isCarrierServiceMessage('10086', '【中国移动】您的验证码是 123456'), false)
  assert.equal(isCarrierServiceMessage('106589666300', '【中国移动】(验证密码)282565。'), false)
})

test('splitBodyWithLinks detects scheme-less short URLs and full URLs without false positives', () => {
  const cmb = splitBodyWithLinks('【招商银行】可点 cmbt.cn/F8ZkdE 或登录掌上生活APP')
  assert.deepEqual(cmb, [
    { text: '【招商银行】可点 ' },
    { text: 'cmbt.cn/F8ZkdE', href: 'https://cmbt.cn/F8ZkdE' },
    { text: ' 或登录掌上生活APP' },
  ])

  const mixed = splitBodyWithLinks('welk.co/8I4vbUWQn3符合条件，详情 https://example.com/a?x=1。')
  assert.equal(mixed.filter((s) => s.href).length, 2)
  assert.equal(mixed[0].href, 'https://welk.co/8I4vbUWQn3')
  assert.equal(mixed[2].href, 'https://example.com/a?x=1')

  const none = splitBodyWithLinks('余额47.82元，版本v2.7.2，联系 foo@cmbt.cn 或 app.cn')
  assert.equal(none.some((s) => s.href), false)
})
