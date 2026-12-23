export const regions = ['北京','上海','广州','深圳','成都','西安','杭州','郑州','武汉','长沙','重庆']
export const channels = [
  { name: '陪诊顾问', icon: 'advisor' }, { name: '培训考证', icon: 'training' },
  { name: '护理服务', icon: 'care', category: 'nursing' },
  { name: '代办服务', icon: 'agency', category: 'agency' },
  { name: '长者陪伴', icon: 'family', category: 'sharedchild' },
]
export const banner = {
  slogan: ['专业陪诊','全国服务平台'], trust: ['持证上岗','保险承保','服务监管'],
  title: ['一站式全程引导陪护，','让您轻松便捷！'], action: '专业陪诊', project: 'halfday',
  gift: ['安享卡：为您安心守护最牵挂的人','送领导、送亲人、送家人，温暖相伴'],
  shared: ['共享儿女 · 暖心陪伴','不是儿女，胜似儿女','子女远程下单 · 上门签到反馈 · 服务全程留痕'],
  recruit: '培训考证 · 认证上岗 · 平台派单 · 灵活接单', footer: '让就医更从容',
}
export const staff = [
  { name: '陈老师', title: '资深陪诊师', exp: '8年经验 · 1260单', id: 'chen', intro: '熟悉三甲医院就诊流程，擅长老年患者陪诊与术后陪护。', avatar: 'chen', score: '4.9', tags: ['老年陪诊','手术陪护'], tagProjects: { 老年陪诊:'halfday', 手术陪护:'surgery' }, projects: ['halfday','surgery'] },
  { name: '林护师', title: '认证陪诊师', exp: '6年经验 · 980单', id: 'lin', intro: '护理专业背景，细致耐心，擅长检查全程陪同与报告代取。', avatar: 'lin', score: '4.8', tags: ['检查陪诊','代取报告'], tagProjects: { 检查陪诊:'checkup', 代取报告:'report' }, projects: ['checkup','report'], cities: ['上海','北京'] },
  { name: '王大夫', title: '专业陪诊师', exp: '10年经验 · 2100单', id: 'wang', intro: '熟悉就诊流程，擅长代问诊及慢病就医规划。', avatar: 'wang', score: '5.0', tags: ['代问诊','慢病管理'], tagProjects: { 代问诊:'consult', 慢病管理:'chronic' }, projects: ['consult','chronic'] },
  { id:'zhao', name:'赵女士', title:'陪诊师', avatar:'zhao', intro:'亲和力强，专注助老服务，提供出入院全流程协助。', exp:'5年经验 · 760单', score:null, tags:['老年陪诊','出入院协助'], tagProjects: { 老年陪诊:'halfday', 出入院协助:'discharge' }, projects:['discharge','halfday','report'] },
]
