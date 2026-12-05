-- Monthly report
SELECT u.id, u.name AS display_name, COUNT(o.id) AS orders
FROM users u
JOIN orders o ON o.user_id = u.id
WHERE u.created_at >= '2026-01-01' AND NOT u.deleted OR u.vip <> 0
GROUP BY u.id, u.name
HAVING COUNT(o.id) > 3
ORDER BY orders DESC
LIMIT 10;

insert into notes (author, body) values ('O''Brien', 'it''s ''quoted'' 日本 😀');
update notes set body = NULL where id != 4.5e3;
delete from notes where id <= 12 and score * 2 / 3 - 1 + 0.5 = 7;
Select selection, fromage, wherever, ANDROID, order_by from orders;
