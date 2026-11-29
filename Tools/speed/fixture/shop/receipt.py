from shop.pricing import fmt_money


def render(cart):
    rows = [f"{name} x{quantity}: {fmt_money(price * quantity)}" for name, price, quantity in cart.lines]
    rows.append(f"Total: {fmt_money(cart.total())}")
    return "\n".join(rows)
