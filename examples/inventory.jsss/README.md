# Product Inventory

Articles in stock with their prices, stock values and VAT. This is the
example workbook of the JSSS format specification.

## Products

One row per article, keyed by its stock keeping unit (`sku`). Prices and
values are euro cents; the VAT rate is a ratio in permille (200 is 20 %).

`net` and `gross` are calculated columns: `net` is `price*quantity`, and
`gross` adds VAT to `net`. The cable row carries a formula override that
grants a fixed discount of EUR 5.00 on its stock value.

The data is invented for illustration.
