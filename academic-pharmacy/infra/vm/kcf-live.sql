\pset footer off
\echo '==================== KAY CARE FARMACIA - BASE DE DATOS EN VIVO ===================='
\echo '                PostgreSQL 16 dentro de la VM de Azure (se actualiza cada 2 s)'
SELECT to_char(now() AT TIME ZONE 'America/Lima', 'HH24:MI:SS') AS hora_lima,
       (SELECT count(*) FROM orders)          AS pedidos,
       (SELECT count(*) FROM order_items)     AS lineas_pedido,
       (SELECT count(*) FROM stock_movements) AS movimientos_stock,
       (SELECT sum(stock) FROM products)      AS unidades_en_stock,
       (SELECT count(*) FROM sessions)        AS sesiones;
\echo '--- Ultimos pedidos (tabla orders) ---'
SELECT number AS pedido, buyer_alias AS comprador, status AS estado, items_count AS items,
       to_char(total_cents/100.0, 'FM9990.00') AS total_s,
       to_char(created_at AT TIME ZONE 'UTC' AT TIME ZONE 'America/Lima', 'DD/MM HH24:MI:SS') AS hora
FROM orders ORDER BY id DESC LIMIT 5;
\echo '--- Ultimas lineas de pedido (tabla order_items) ---'
SELECT o.number AS pedido, i.sku, left(i.product_name, 32) AS producto, i.quantity AS cant,
       to_char(i.line_total_cents/100.0, 'FM9990.00') AS importe_s
FROM order_items i JOIN orders o ON o.id = i.order_id ORDER BY i.id DESC LIMIT 5;
\echo '--- Ultimos movimientos de stock (tabla stock_movements) ---'
SELECT to_char(m.created_at AT TIME ZONE 'UTC' AT TIME ZONE 'America/Lima', 'HH24:MI:SS') AS hora,
       p.sku, left(p.name, 30) AS producto, m.delta, m.stock_after AS stock_queda, m.reason AS motivo,
       m.reference AS referencia
FROM stock_movements m JOIN products p ON p.id = m.product_id ORDER BY m.id DESC LIMIT 6;
\echo '--- Productos con menos stock (tabla products) ---'
SELECT sku, left(name, 34) AS producto, stock, to_char(price_cents/100.0, 'FM9990.00') AS precio_s
FROM products ORDER BY stock ASC, sku LIMIT 5;
