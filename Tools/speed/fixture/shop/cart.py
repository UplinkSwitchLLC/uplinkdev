from shop.pricing import fmt_money, parse_price


class Cart:
    def __init__(self):
        self.lines = []

    def add(self, name, price_text, quantity=1):
        self.lines.append((name, parse_price(price_text), quantity))

    def total(self):
        return round(sum(price * quantity for _, price, quantity in self.lines), 2)

    def summary(self):
        return f"{len(self.lines)} lines, {fmt_money(self.total())}"
