type Cart = { items: { price: number }[] }

/** The cart's total; the cart may not have loaded yet. */
function total(cart?: Cart): number {
  return cart!.items.reduce((sum, item) => sum + item.price, 0)
}

export function render(): void {
  const heading = document.querySelector('h1')!
  heading.textContent = `Total: ${total()}`
}

setTimeout(render, 0)
