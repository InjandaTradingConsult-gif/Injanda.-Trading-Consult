-- OPTIONAL. Deletes ALL products, banners, categories and stock history.
-- Run only if you imported the old sample data and want a clean start. Cannot be undone.
delete from stock_log;
delete from products;
delete from banners;
delete from categories;
