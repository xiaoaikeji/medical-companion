export const longNickname = '陪家人看病的超长昵称测试用户小艾'

export function profileScenarios(team, demoMode) {
  const labels = [
    '普通用户', '长昵称', '审核中', '休息中', '接单中', '人员停用', '外观 A', '外观 B', '外观 C', '应用暂停',
    '模拟账号二', '返回账号一', '重置样例', '切换入驻开关', '核验失败', '提交失败', '登录失败',
    '过期续登', '注销检查', '账号停用', '列表失败', '打开上次模拟提醒', '补齐至10份档案',
  ]
  const options = labels.map(label => ({ label }))
  for (const worker of team) options.push({ label: '测试账号 · ' + worker.name, account: worker.user })
  if (demoMode) {
    for (const label of ['保存本轮虚构样例到本机', '继续上轮虚构样例', '清结测试账号']) options.push({ label })
  }
  if (demoMode) options.push({ label: '订单角标与长列表', orderSlot: 'order-badges' }, { label: '无订单账号', orderSlot: 'order-empty' })
  return options
}

export function sampleApplication(choice) {
  if (choice === '普通用户') return null
  if (!['审核中', '休息中', '接单中', '人员停用'].includes(choice)) return
  return {
    id: 'R01', name: '艾老师', region: '上海', scope: '全市', skill: '陪诊', bound: true,
    status: choice === '审核中' ? choice : '已通过', rest: choice === '休息中', disabled: choice === '人员停用',
  }
}
