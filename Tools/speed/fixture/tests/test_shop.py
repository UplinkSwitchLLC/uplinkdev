import unittest

from shop.cart import Cart
from shop.pricing import fmt_money, parse_price
from shop.receipt import render


class ShopTests(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(parse_price(" $1,234.50 "), 1234.5)

    def test_money(self):
        self.assertEqual(fmt_money(3), "$3.00")

    def test_receipt(self):
        cart = Cart()
        cart.add("tea", "2.50", 2)
        self.assertIn("Total: $5.00", render(cart))


if __name__ == "__main__":
    unittest.main()
