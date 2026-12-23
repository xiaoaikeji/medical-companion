// 仅由 PEIZHEN_PREVIEW 页面引用。联调时在这里接入已确认的业务接口，失败交由页面处理。
import { catalogSample } from '../mock/catalog.js'
import { previewRequest } from '../mock/request.js'
import { availability } from '../utils/catalog.js'

export async function loadCatalog(region, scene) {
  await previewRequest(scene)
  const { days, items, categories, home, candidates } = catalogSample(region, scene)
  const people = region ? candidates.flatMap(person => {
    if (person.cities && !person.cities.includes(region)) return []
    const prices = items.filter(item => person.projects.includes(item.id) && !availability(item, region, days))
    return prices.length ? [{ ...person, price: Math.min(...prices.map(item => item.price)) }] : []
  }) : []
  return { region, days, categories, items, people, scene, home: home ? { ...home, people } : {} }
}
