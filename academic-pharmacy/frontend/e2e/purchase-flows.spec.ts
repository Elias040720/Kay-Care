import { test, expect, type APIRequestContext, type Page } from '@playwright/test'
import { randomUUID } from 'node:crypto'

/**
 * Flujos de compra de punta a punta contra el stack en marcha.
 *   BASE_URL=http://localhost:8088 npx playwright test e2e/purchase-flows.spec.ts
 * Con ADMIN_PASSWORD también recorre la gestión del pedido en el panel.
 */
const API = '/api/v1/store'

interface P { id: number; slug: string; name: string; price_cents: number; stock: number }

const problems: string[] = []

function watch(page: Page) {
  // 401 (sin sesión en el login), 404/409/422 son respuestas esperadas en los casos de error que se prueban aquí.
  page.on('console', (m) => m.type() === 'error' && !/status of (401|404|409|422)/.test(m.text()) && problems.push(`console: ${m.text()}`))
  page.on('pageerror', (e) => problems.push(`pageerror: ${e.message}`))
  page.on('response', (r) => r.status() >= 500 && problems.push(`HTTP ${r.status()} ${r.url()}`))
}

async function products(request: APIRequestContext): Promise<P[]> {
  const r = await request.get(`${API}/products?per_page=48`)
  expect(r.ok()).toBeTruthy()
  return (await r.json()).data
}

async function stockOf(request: APIRequestContext, slug: string): Promise<number> {
  return (await (await request.get(`${API}/products/${slug}`)).json()).data.stock
}

async function apiBuy(request: APIRequestContext, id: number, quantity: number) {
  return request.post(`${API}/checkout`, {
    headers: { 'Idempotency-Key': `e2e-${randomUUID()}`, Accept: 'application/json' },
    data: { buyer_alias: 'Comprador Paralelo', accept_demo_terms: true, items: [{ product_id: id, quantity }] },
  })
}

const money = (cents: number) => `S/ ${(cents / 100).toFixed(2)}`

async function fillCheckout(page: Page, alias = 'Comprador Demo 07') {
  await page.getByTestId('buyer-alias').fill(alias)
  await page.getByTestId('accept-terms').check()
}

test.describe.configure({ mode: 'serial' })

test('1. catálogo + detalle → carrito → checkout → confirmación', async ({ page, request }) => {
  watch(page)
  const all = (await products(request)).filter((p) => p.stock >= 6)
  const [a, b] = all
  const stockA = await stockOf(request, a.slug)
  const stockB = await stockOf(request, b.slug)

  await page.goto(`/catalogo?q=${encodeURIComponent(a.name)}`)
  await page.getByRole('button', { name: `Agregar ${a.name} al carrito` }).click()
  await expect(page.getByRole('button', { name: /Mi carrito/ })).toContainText('1')

  await page.goto(`/producto/${b.slug}`)
  await expect(page.getByTestId('detail-price')).toBeVisible()
  await page.getByRole('button', { name: /Aumentar cantidad/ }).click()
  await page.getByRole('button', { name: /Aumentar cantidad/ }).click()
  await page.getByTestId('detail-add').click()

  const drawer = page.getByTestId('cart-drawer')
  await expect(drawer).toBeVisible()
  await expect(drawer.getByTestId('cart-line')).toHaveCount(2)
  await expect(page.getByTestId('cart-total')).toHaveText(money(a.price_cents + 3 * b.price_cents))

  // Cambiar cantidades en el drawer: +1 a A, −1 a B.
  await drawer.getByRole('button', { name: `Aumentar cantidad de ${a.name}` }).click()
  await drawer.getByRole('button', { name: `Disminuir cantidad de ${b.name}` }).click()
  const expected = 2 * a.price_cents + 2 * b.price_cents
  await expect(page.getByTestId('cart-total')).toHaveText(money(expected))

  await expect(page.getByTestId('go-checkout')).toBeEnabled()
  await page.getByTestId('go-checkout').click()
  await expect(page).toHaveURL(/\/checkout$/)
  await expect(page.getByTestId('checkout-total')).toHaveText(money(expected))

  // Validación del formulario.
  await page.getByTestId('place-order').click()
  await expect(page.getByText('Usa al menos 3 caracteres.')).toBeVisible()
  await expect(page.getByText('Confirma que entiendes que es una simulación.')).toBeVisible()

  await fillCheckout(page)
  // Doble clic: debe crearse un solo pedido.
  await page.getByTestId('place-order').dblclick()
  await expect(page).toHaveURL(/\/pedido\/KCF-\d{4}-\d{6}\?token=/)
  await expect(page.getByTestId('confirmation-title')).toHaveText('Pedido realizado en entorno de demostración')
  await expect(page.getByText(money(expected)).last()).toBeVisible()
  await expect(page.getByRole('button', { name: /Mi carrito/ })).toContainText('0')

  expect(await stockOf(request, a.slug)).toBe(stockA - 2)
  expect(await stockOf(request, b.slug)).toBe(stockB - 2)

  // La confirmación sobrevive a una recarga y no se ve con un token falso.
  const number = await page.getByTestId('order-number').innerText()
  await page.reload()
  await expect(page.getByTestId('order-number')).toHaveText(number)
  await page.goto(`/pedido/${number}?token=falso`)
  await expect(page.getByTestId('order-number')).toHaveCount(0)
  await expect(page.getByText('No encontramos ese pedido').first()).toBeVisible()
})

test('2. el stock cambia mientras el cliente compra', async ({ page, request }) => {
  watch(page)
  const p = (await products(request)).filter((x) => x.stock >= 4 && x.stock <= 40).sort((x, y) => x.stock - y.stock)[0]
  test.skip(!p, 'sin producto adecuado')

  await page.goto(`/producto/${p.slug}`)
  await page.getByRole('button', { name: /Aumentar cantidad/ }).click()
  await page.getByRole('button', { name: /Aumentar cantidad/ }).click()
  await page.getByTestId('detail-add').click()
  await expect(page.getByTestId('cart-drawer').getByTestId('cart-line')).toHaveCount(1)
  // El checkout revisa el stock al abrirse: se espera esa revisión para que
  // el cambio de stock ocurra después, justo antes de confirmar.
  const checked = page.waitForResponse((r) => r.url().includes('/cart/validate') && r.request().frame().url().includes('/checkout'))
  await page.getByTestId('go-checkout').click()
  await expect(page).toHaveURL(/\/checkout$/)
  await checked

  // Otro comprador se lleva casi todo: quedan 2 y el carrito pide 3.
  let left = await stockOf(request, p.slug)
  while (left > 2) {
    const n = Math.min(10, left - 2)
    expect((await apiBuy(request, p.id, n)).status()).toBe(201)
    left -= n
  }

  await fillCheckout(page)
  await page.getByTestId('place-order').click()
  await expect(page.getByTestId('checkout-error')).toContainText('El stock cambió')
  await expect(page.getByText('Stock disponible: 2')).toBeVisible()
  await expect(page.getByTestId('place-order')).toBeDisabled()

  // Ajustar en el carrito y completar.
  await page.getByRole('button', { name: 'Ajustar carrito' }).click()
  const drawer = page.getByTestId('cart-drawer')
  await drawer.getByRole('button', { name: `Disminuir cantidad de ${p.name}` }).click()
  await page.getByTestId('go-checkout').click()
  await fillCheckout(page)
  await page.getByTestId('place-order').click()
  await expect(page).toHaveURL(/\/pedido\/KCF-/)
  expect(await stockOf(request, p.slug)).toBe(0)

  // Agotado: la tarjeta y el detalle no permiten agregarlo.
  await page.goto(`/producto/${p.slug}`)
  await expect(page.getByText('Producto agotado en la tienda demostrativa.')).toBeVisible()
  await expect(page.getByTestId('detail-add')).toHaveCount(0)
  await page.goto(`/catalogo?q=${encodeURIComponent(p.name)}`)
  await expect(page.getByTestId('product-card').first().getByTestId('add-to-cart')).toBeDisabled()
})

test('3. carrito persistente, quitar productos y carrito vacío', async ({ page, request }) => {
  watch(page)
  const [a, b] = (await products(request)).filter((p) => p.stock >= 3)
  await page.goto(`/producto/${a.slug}`)
  await page.getByTestId('detail-add').click()
  await page.goto(`/producto/${b.slug}`)
  await page.getByTestId('detail-add').click()
  await page.reload()
  await page.getByRole('button', { name: /Mi carrito/ }).click()
  const drawer = page.getByTestId('cart-drawer')
  await expect(drawer.getByTestId('cart-line')).toHaveCount(2)
  await drawer.getByRole('button', { name: `Quitar ${a.name}` }).click()
  await expect(drawer.getByTestId('cart-line')).toHaveCount(1)
  await drawer.getByRole('button', { name: `Quitar ${b.name}` }).click()
  await expect(drawer.getByText('Tu carrito está vacío')).toBeVisible()
  await page.goto('/checkout')
  await expect(page.getByText('No hay productos en el carrito')).toBeVisible()
})

test('4. compra completa en móvil', async ({ browser, request }) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, reducedMotion: 'reduce' })
  const page = await context.newPage()
  watch(page)
  const p = (await products(request)).filter((x) => x.stock >= 3)[0]
  await page.goto(`/producto/${p.slug}`)
  await page.getByTestId('detail-add').click()
  await expect(page.getByTestId('go-checkout')).toBeVisible()
  await page.getByTestId('go-checkout').click()
  await fillCheckout(page, 'Comprador Movil')
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true)
  await page.getByTestId('place-order').click()
  await expect(page).toHaveURL(/\/pedido\/KCF-/)
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true)
  await context.close()
})

test('5. panel: el pedido avanza de estado y cancelar devuelve stock', async ({ page, request }) => {
  const password = process.env.ADMIN_PASSWORD
  test.skip(!password, 'Define ADMIN_PASSWORD')
  watch(page)
  const p = (await products(request)).filter((x) => x.stock >= 3)[0]
  const r1 = await (await apiBuy(request, p.id, 1)).json()
  const r2 = await (await apiBuy(request, p.id, 2)).json()
  const before = await stockOf(request, p.slug)

  await page.goto('/admin/login')
  await page.getByTestId('admin-email').fill(process.env.ADMIN_EMAIL ?? 'admin@farmacia.demo')
  await page.getByTestId('admin-password').fill(password!)
  await page.getByTestId('admin-submit').click()
  await expect(page.getByTestId('kpi-orders')).toBeVisible()

  const open = async (number: string) => {
    await page.getByRole('complementary', { name: 'Navegación de administración' }).getByRole('link', { name: 'Pedidos' }).click()
    await page.getByTestId('order-row').filter({ hasText: number }).getByRole('link').first().click()
    await expect(page.getByTestId('admin-order-number')).toHaveText(number)
  }
  const move = async (to: string, label: string) => {
    await page.getByTestId(`transition-${to}`).click()
    await page.getByTestId('confirm-transition').click()
    await expect(page.getByTestId('admin-order-status')).toHaveText(label)
  }

  await open(r1.data.number)
  await move('confirmed', 'Confirmado')
  await move('preparing', 'En preparación')
  await move('ready', 'Listo para recoger')
  await move('delivered', 'Entregado')
  await expect(page.locator('[data-testid^="transition-"]')).toHaveCount(0)

  await open(r2.data.number)
  await move('cancelled', 'Cancelado')
  expect(await stockOf(request, p.slug)).toBe(before + 2)

  // El cliente ve el nuevo estado en su confirmación.
  await page.goto(`/pedido/${r1.data.number}?token=${r1.lookup_token}`)
  await expect(page.getByText(/Entregado/).first()).toBeVisible()
})

test.afterAll(() => {
  // Errores de consola, excepciones y respuestas 5xx en cualquier flujo.
  expect(problems, problems.join('\n')).toEqual([])
})
