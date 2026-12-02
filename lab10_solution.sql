-- Laboratory Work 10: SQL Transactions and Isolation Levels
-- PostgreSQL. The parts that need ONE session are runnable as they are.
-- The parts that need TWO sessions (Tasks 4-6, Exercises 3-4) are written
-- below as numbered steps "Terminal 1 / Terminal 2"; open two psql windows
-- and paste the steps in the numbered order. Expected results are in
-- lab10_report.md (real output of these exact commands).




-- 3.1 Setup

DROP TABLE IF EXISTS accounts, products CASCADE;

CREATE TABLE accounts (
    id SERIAL PRIMARY KEY,
    name VARCHAR(100) NOT NULL,
    balance DECIMAL(10, 2) DEFAULT 0.00
);

CREATE TABLE products (
    id SERIAL PRIMARY KEY,
    shop VARCHAR(100) NOT NULL,
    product VARCHAR(100) NOT NULL,
    price DECIMAL(10, 2) NOT NULL
);

INSERT INTO accounts (name, balance) VALUES
    ('Alice', 1000.00),
    ('Bob', 500.00),
    ('Wally', 750.00);

INSERT INTO products (shop, product, price) VALUES
    ('Joe''s Shop', 'Coke', 2.50),
    ('Joe''s Shop', 'Pepsi', 3.00);



-- 3.2 Task 1: basic transaction with COMMIT

BEGIN;
UPDATE accounts SET balance = balance - 100.00
    WHERE name = 'Alice';
UPDATE accounts SET balance = balance + 100.00
    WHERE name = 'Bob';
COMMIT;

SELECT * FROM accounts ORDER BY id;
-- a) Alice 900.00, Bob 600.00 (Wally unchanged, 750.00).
-- b) Both UPDATEs must succeed or fail together (atomicity). Otherwise
--    money would be created or destroyed.
-- c) Without a transaction each UPDATE commits on its own. A crash between
--    them leaves Alice debited and Bob not credited: 100.00 disappears.
--    With a transaction the unfinished work is rolled back automatically.



-- 3.3 Task 2: ROLLBACK

BEGIN;
UPDATE accounts SET balance = balance - 500.00
    WHERE name = 'Alice';
SELECT * FROM accounts WHERE name = 'Alice';
-- Oops! Wrong amount, let's undo
ROLLBACK;
SELECT * FROM accounts WHERE name = 'Alice';
-- a) 400.00 (900.00 - 500.00, visible only inside this transaction).
-- b) 900.00: the update was undone.
-- c) On a failed step or error, a violated business rule (insufficient funds),
--    a failed payment, a user cancelling, a constraint violation, an
--    exception in the application code.


-- 3.4 Task 3: SAVEPOINT

BEGIN;
UPDATE accounts SET balance = balance - 100.00
    WHERE name = 'Alice';
SAVEPOINT my_savepoint;
UPDATE accounts SET balance = balance + 100.00
    WHERE name = 'Bob';
-- Oops, should transfer to Wally instead
ROLLBACK TO my_savepoint;
UPDATE accounts SET balance = balance + 100.00
    WHERE name = 'Wally';
COMMIT;

SELECT * FROM accounts ORDER BY id;
-- a) Alice 800.00, Bob 600.00, Wally 850.00.
-- b) Bob was credited only INSIDE the open transaction (his balance showed
--    700.00 there). ROLLBACK TO my_savepoint undid it before COMMIT, so the
--    credit was never committed and no other session ever saw it.
-- c) A savepoint undoes only the part after it: Alice's debit is kept and
--    the whole thing is still one atomic transaction. Starting a new
--    transaction instead would commit the first part separately, and a
--    full ROLLBACK would throw away the good work too.



-- 3.5 Task 4: isolation levels (TWO TERMINALS)
-- Before each scenario reset the table:
--   TRUNCATE products RESTART IDENTITY;
--   INSERT INTO products (shop, product, price) VALUES
--       ('Joe''s Shop','Coke',2.50), ('Joe''s Shop','Pepsi',3.00);
--
-- Scenario A: READ COMMITTED
--  1. Terminal 1:  BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
--                  SELECT * FROM products WHERE shop = 'Joe''s Shop';
--  2. Terminal 2:  BEGIN;
--                  DELETE FROM products WHERE shop = 'Joe''s Shop';
--                  INSERT INTO products (shop, product, price)
--                      VALUES ('Joe''s Shop', 'Fanta', 3.50);
--                  COMMIT;
--  3. Terminal 1:  SELECT * FROM products WHERE shop = 'Joe''s Shop';
--                  COMMIT;
--
-- Scenario B: SERIALIZABLE  (reset the table first, then repeat 1-3 with)
--                  BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE;




-- 3.6 Task 5: phantom read (TWO TERMINALS), reset the table first
--  1. Terminal 1:  BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ;
--                  SELECT MAX(price), MIN(price) FROM products
--                      WHERE shop = 'Joe''s Shop';
--  2. Terminal 2:  BEGIN;
--                  INSERT INTO products (shop, product, price)
--                      VALUES ('Joe''s Shop', 'Sprite', 4.00);
--                  COMMIT;
--  3. Terminal 1:  SELECT MAX(price), MIN(price) FROM products
--                      WHERE shop = 'Joe''s Shop';
--                  COMMIT;
-- (Optional contrast: repeat with READ COMMITTED in step 1.)




-- 3.7 Task 6: dirty read (TWO TERMINALS)
-- Reset the table and add Fanta first:
--   TRUNCATE products RESTART IDENTITY;
--   INSERT INTO products (shop, product, price) VALUES
--       ('Joe''s Shop','Coke',2.50), ('Joe''s Shop','Pepsi',3.00),
--       ('Joe''s Shop','Fanta',3.50);
--  1. Terminal 1:  BEGIN TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
--                  SELECT * FROM products WHERE shop = 'Joe''s Shop';
--  2. Terminal 2:  BEGIN;
--                  UPDATE products SET price = 99.99 WHERE product = 'Fanta';
--                  -- do NOT commit yet
--  3. Terminal 1:  SELECT * FROM products WHERE shop = 'Joe''s Shop';
--  4. Terminal 2:  ROLLBACK;
--  5. Terminal 1:  SELECT * FROM products WHERE shop = 'Joe''s Shop';
--                  COMMIT;




-- 4. Exercise 1: transfer 200 from Bob to Wally only if Bob has enough

CREATE OR REPLACE FUNCTION transfer_funds(p_from VARCHAR, p_to VARCHAR, p_amount NUMERIC)
RETURNS VOID AS $$
DECLARE
    v_balance NUMERIC;
BEGIN
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'Transfer amount must be positive, got %', p_amount;
    END IF;

    -- lock the source row so nobody can change the balance while we check it
    SELECT balance INTO v_balance FROM accounts WHERE name = p_from FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Account % does not exist', p_from;
    END IF;

    PERFORM 1 FROM accounts WHERE name = p_to FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Account % does not exist', p_to;
    END IF;

    IF v_balance < p_amount THEN
        RAISE EXCEPTION 'Insufficient funds: % has %, needs %', p_from, v_balance, p_amount;
    END IF;

    UPDATE accounts SET balance = balance - p_amount WHERE name = p_from;
    UPDATE accounts SET balance = balance + p_amount WHERE name = p_to;
END;
$$ LANGUAGE plpgsql;

-- Success: Bob has 600.00 >= 200.00
BEGIN;
SELECT transfer_funds('Bob', 'Wally', 200.00);
COMMIT;
SELECT * FROM accounts ORDER BY id;     -- Alice 800, Bob 400, Wally 1050

-- Failure: Bob now has 400.00 < 5000.00. The error is caught so the script
-- continues; the exception undoes everything the function did.
DO $$
BEGIN
    PERFORM transfer_funds('Bob', 'Wally', 5000.00);
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR: %', SQLERRM;
END $$;
SELECT * FROM accounts ORDER BY id;     -- unchanged: 800 / 400 / 1050

-- Unknown account:
DO $$
BEGIN
    PERFORM transfer_funds('Bob', 'Nobody', 10.00);
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'ERROR: %', SQLERRM;
END $$;
SELECT * FROM accounts ORDER BY id;     -- unchanged



-- 4. Exercise 2: multiple savepoints

TRUNCATE products RESTART IDENTITY;
INSERT INTO products (shop, product, price) VALUES
    ('Joe''s Shop', 'Coke', 2.50),
    ('Joe''s Shop', 'Pepsi', 3.00);

BEGIN;
INSERT INTO products (shop, product, price) VALUES ('Joe''s Shop', 'Lemonade', 2.00);
SAVEPOINT sp1;
UPDATE products SET price = 2.75 WHERE product = 'Lemonade';
SAVEPOINT sp2;
DELETE FROM products WHERE product = 'Lemonade';
ROLLBACK TO sp1;
COMMIT;

SELECT * FROM products ORDER BY id;
-- Final state: Coke 2.50, Pepsi 3.00, Lemonade 2.00.
-- ROLLBACK TO sp1 undid the DELETE and the price UPDATE (both happened after
-- sp1) and also destroyed sp2; the INSERT happened before sp1, so it stays.



-- 4. Exercise 3: two users withdraw from the same account (TWO TERMINALS)
-- Setup:
--   CREATE TABLE shared_account (id INT PRIMARY KEY, owner TEXT, balance NUMERIC(10,2));
--   INSERT INTO shared_account VALUES (1, 'Carol', 100.00);
-- Each user wants to withdraw 80.00 (balance 100.00: only ONE may succeed).
-- Reset before each scenario:  UPDATE shared_account SET balance = 100.00;
--
-- S1  READ COMMITTED, naive read-compute-write (the app computes 100-80=20)
--  1. T1: BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
--         SELECT balance FROM shared_account WHERE id = 1;       -- 100.00
--  2. T2: BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
--         SELECT balance FROM shared_account WHERE id = 1;       -- 100.00
--  3. T1: UPDATE shared_account SET balance = 20.00 WHERE id = 1;  COMMIT;
--  4. T2: UPDATE shared_account SET balance = 20.00 WHERE id = 1;  COMMIT;
--         -- both succeeded, balance 20.00: LOST UPDATE (160 paid out)
--
-- S2 / S3  same code, but BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ
--          (S2) or SERIALIZABLE (S3) in steps 1 and 2
--         -- step 4 fails: ERROR: could not serialize access due to concurrent update
--         -- T2 must ROLLBACK and retry in a new transaction: it reads 20.00 and refuses
--
-- S4  READ COMMITTED + SELECT ... FOR UPDATE
--  1. T1: BEGIN;  SELECT balance FROM shared_account WHERE id = 1 FOR UPDATE;
--  2. T2: BEGIN;  SELECT balance FROM shared_account WHERE id = 1 FOR UPDATE;
--         -- T2 WAITS (row is locked by T1)
--  3. T1: UPDATE shared_account SET balance = balance - 80.00 WHERE id = 1;  COMMIT;
--         -- T2 resumes and reads 20.00 -> refuses the withdrawal -> ROLLBACK
--
-- S5  READ COMMITTED + one atomic conditional UPDATE
--  1. T1: BEGIN;  UPDATE shared_account SET balance = balance - 80.00
--                  WHERE id = 1 AND balance >= 80.00;              -- UPDATE 1
--  2. T2: BEGIN;  UPDATE shared_account SET balance = balance - 80.00
--                  WHERE id = 1 AND balance >= 80.00;              -- WAITS
--  3. T1: COMMIT;                                                  -- T2 gets UPDATE 0
--  4. T2: COMMIT;




-- 4. Exercise 4: Sally sees MAX < MIN (TWO TERMINALS, Sells relation)
-- Setup:
--   CREATE TABLE sells (shop VARCHAR(100), product VARCHAR(100), price DECIMAL(10,2));
--   INSERT INTO sells VALUES ('Joe''s Shop','Coke',2.50), ('Joe''s Shop','Pepsi',3.00);
-- Reset before each scenario:  TRUNCATE sells;  and the INSERT above.
--
-- 1. The problem (nobody uses transactions)
--    Sally: SELECT MAX(price) FROM sells WHERE shop = 'Joe''s Shop';   -- 3.00
--    Joe:   DELETE FROM sells WHERE shop = 'Joe''s Shop';
--           INSERT INTO sells VALUES ('Joe''s Shop', 'Fanta', 3.50);
--    Sally: SELECT MIN(price) FROM sells WHERE shop = 'Joe''s Shop';   -- 3.50
--    -> MAX 3.00 < MIN 3.50: impossible for one consistent state
--    (If Sally's query runs between Joe's DELETE and INSERT she sees NULL.)
--
-- 2. Joe uses a transaction (fixes Sally seeing an empty shop), but Sally
--    still runs two separate statements: her MAX/MIN can still disagree.
--    Joe: BEGIN; DELETE ...; INSERT ...; COMMIT;
--
-- 3. Both use transactions: Sally reads inside ONE REPEATABLE READ transaction
--    Sally: BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ;
--           SELECT MAX(price) FROM sells WHERE shop = 'Joe''s Shop';   -- 3.00
--    Joe:   BEGIN; DELETE ...; INSERT ...; COMMIT;
--    Sally: SELECT MIN(price) FROM sells WHERE shop = 'Joe''s Shop';   -- 2.50
--           COMMIT;     -- consistent: MAX 3.00 >= MIN 2.50
--
-- 3b. Alternative: ask for both in ONE statement
--    SELECT MAX(price), MIN(price) FROM sells WHERE shop = 'Joe''s Shop';

