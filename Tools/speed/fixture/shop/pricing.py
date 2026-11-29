def parse_price(text):
    cleaned = text.strip().lstrip("$").replace(",", "")
    if not cleaned:
        return 0.0
    return round(float(cleaned) * 1.0, 2)


def fmt_money(amount):
    return f"${amount:,.2f}"
