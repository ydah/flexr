SELECT "double quoted", `backtick`, @var, #hash, $1, ?, :name
FROM t WHERE a = 'unterminated
AND b == c || d && e % f ^ g ~ h [i] {j}
/* block comment */ select 1.;
