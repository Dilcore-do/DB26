# Laboratory Work 10: SQL Transactions and Isolation Levels

**Environment:** PostgreSQL 16.15, `psql`. The tasks that need two sessions were run in two real `psql` processes (Terminal 1 and Terminal 2) in the order shown. All outputs below are copied from those sessions, not written by hand. Statements are echoed by `psql` just before their result.

**Reproducing:** the commands are in `lab10_solution.sql` (single-session parts run as they are; two-terminal parts are listed as numbered steps).

**Screenshots:** the lab asks for screenshots. The transcripts below are the text output of the same commands; take screenshots of the same runs if your instructor requires images.

**Resets:** before each two-terminal scenario the `products` table was reset to its initial data (Coke 2.50, Pepsi 3.00; Task 6 also has Fanta 3.50), otherwise the scenarios cannot be repeated. Each reset is stated in the transcript.

---

## Important: PostgreSQL does not behave exactly like the table in section 2.4

The lab's table lists the phenomena that the **SQL standard allows** at each level. PostgreSQL is stricter in two places. This was **observed** in the tasks below:

| Level | Allowed by the standard (lab table) | Observed in PostgreSQL |
|---|---|---|
| READ UNCOMMITTED | dirty reads, non-repeatable reads, phantoms | **behaves as READ COMMITTED**: no dirty read (Task 6) |
| READ COMMITTED | non-repeatable reads, phantoms | same: the second read sees the other transaction's commit (Tasks 4A, 5 contrast) |
| REPEATABLE READ | phantom reads | **no phantoms**: the transaction keeps one snapshot (Task 5); may fail with a serialization error on concurrent update (Exercise 3) |
| SERIALIZABLE | none | none; conflicting transactions can be aborted and must be retried (Exercise 3) |

So the answers to "does Terminal 1 see...?" below describe what PostgreSQL really did, and each answer also says what the standard would allow.

---

## 3.1 Setup

```text
[psql]
CREATE TABLE accounts (
    id SERIAL PRIMARY KEY,
    name VARCHAR(100) NOT NULL,
    balance DECIMAL(10, 2) DEFAULT 0.00
);
CREATE TABLE
CREATE TABLE products (
    id SERIAL PRIMARY KEY,
    shop VARCHAR(100) NOT NULL,
    product VARCHAR(100) NOT NULL,
    price DECIMAL(10, 2) NOT NULL
);
CREATE TABLE
INSERT INTO accounts (name, balance) VALUES
    ('Alice', 1000.00),
    ('Bob', 500.00),
    ('Wally', 750.00);
INSERT 0 3
INSERT INTO products (shop, product, price) VALUES
    ('Joe''s Shop', 'Coke', 2.50),
    ('Joe''s Shop', 'Pepsi', 3.00);
INSERT 0 2
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice | 1000.00
  2 | Bob   |  500.00
  3 | Wally |  750.00
(3 rows)

SELECT * FROM products ORDER BY id;
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
(2 rows)
```

---

## 3.2 Task 1: Basic transaction with COMMIT

```text
[psql]
BEGIN;
BEGIN
UPDATE accounts SET balance = balance - 100.00
    WHERE name = 'Alice';
UPDATE 1
UPDATE accounts SET balance = balance + 100.00
    WHERE name = 'Bob';
UPDATE 1
COMMIT;
COMMIT
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice |  900.00
  2 | Bob   |  600.00
  3 | Wally |  750.00
(3 rows)
```

**a) Balances after the transaction:** Alice **900.00**, Bob **600.00** (Wally is unchanged, 750.00). Total money is still 2250.00.

**b) Why one transaction:** the debit and the credit are one logical operation. Grouped in one transaction they are atomic: both are applied, or neither. Without it another session (or a failure) could see or leave a state where Alice has been debited and Bob not credited, so 100.00 would be destroyed.

**c) A crash between the two UPDATEs without a transaction.** Without `BEGIN` every statement commits by itself, so the first UPDATE is already permanent. To show this safely, I used a scratch table `accounts_demo` (Alice 1000, Bob 500) and killed the session with `pg_terminate_backend` after the first UPDATE:

```text
-- Scratch table accounts_demo (Alice 1000, Bob 500). NO transaction: every statement auto-commits.
[Session C (no transaction)]
UPDATE accounts_demo SET balance = balance - 100.00 WHERE name = 'Alice';
UPDATE 1
-- CRASH: the server kills this session before the second UPDATE (credit to Bob) is ever sent.
[check from another session]
 name  | balance 
-------+---------
 Alice |  900.00
 Bob   |  500.00
(2 rows)

 total_money 
-------------
     1400.00
(1 row)
```

Alice lost 100.00, Bob was never credited, and the total dropped from 1500.00 to **1400.00**: the money vanished. Same scenario **with** a transaction (the crash happens before `COMMIT`):

```text
-- Same scratch table reset to Alice 1000, Bob 500. This time the two UPDATEs are inside BEGIN ... COMMIT.
[Session C (with transaction)]
BEGIN;
BEGIN
UPDATE accounts_demo SET balance = balance - 100.00 WHERE name = 'Alice';
UPDATE 1
SELECT name, balance FROM accounts_demo ORDER BY name;
 name  | balance 
-------+---------
 Alice |  900.00
 Bob   |  500.00
(2 rows)
-- CRASH: the server kills this session before the second UPDATE and before COMMIT.
[check from another session]
 name  | balance 
-------+---------
 Alice | 1000.00
 Bob   |  500.00
(2 rows)

 total_money 
-------------
     1500.00
(1 row)
```

Nothing was applied: Alice 1000.00, Bob 500.00, total **1500.00**. Uncommitted work is undone automatically after a crash.

---

## 3.3 Task 2: Using ROLLBACK

```text
[psql]
BEGIN;
BEGIN
UPDATE accounts SET balance = balance - 500.00
    WHERE name = 'Alice';
UPDATE 1
SELECT * FROM accounts WHERE name = 'Alice';
 id | name  | balance 
----+-------+---------
  1 | Alice |  400.00
(1 row)

-- Oops! Wrong amount, let's undo
ROLLBACK;
ROLLBACK
SELECT * FROM accounts WHERE name = 'Alice';
 id | name  | balance 
----+-------+---------
  1 | Alice |  900.00
(1 row)
```

**a)** Alice's balance after the UPDATE and before ROLLBACK: **400.00** (900.00 − 500.00; visible only inside this transaction).

**b)** After ROLLBACK: **900.00**. The update was undone completely.

**c) When to use ROLLBACK in a real application:** when a step fails or throws an exception; when a business rule is violated (insufficient funds, out of stock); when a payment is declined; when the user cancels; when a constraint violation occurs midway through a multi-step operation; when a validation after the change shows it must not be kept.

---

## 3.4 Task 3: Working with SAVEPOINTs

```text
[psql]
BEGIN;
BEGIN
UPDATE accounts SET balance = balance - 100.00
    WHERE name = 'Alice';
UPDATE 1
SAVEPOINT my_savepoint;
SAVEPOINT
UPDATE accounts SET balance = balance + 100.00
    WHERE name = 'Bob';
UPDATE 1
-- (added for demonstration) inside the transaction Bob IS credited:
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice |  800.00
  2 | Bob   |  700.00
  3 | Wally |  750.00
(3 rows)

-- Oops, should transfer to Wally instead
ROLLBACK TO my_savepoint;
ROLLBACK
-- (added for demonstration) the credit to Bob is gone, Alice's debit is kept:
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice |  800.00
  2 | Bob   |  600.00
  3 | Wally |  750.00
(3 rows)

UPDATE accounts SET balance = balance + 100.00
    WHERE name = 'Wally';
UPDATE 1
COMMIT;
COMMIT
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice |  800.00
  2 | Bob   |  600.00
  3 | Wally |  850.00
(3 rows)
```

The two extra `SELECT`s were added to show the intermediate states.

**a) Balances after COMMIT:** Alice **800.00**, Bob **600.00**, Wally **850.00**.

**b) Was Bob's account ever credited?** Only **inside the open transaction**: right after the second UPDATE his balance showed 700.00 in this session. `ROLLBACK TO my_savepoint` undid it before `COMMIT`, so the credit was never committed and no other session could see it. In the final state Bob has 600.00 (the amount from Task 1).

**c) Advantage of SAVEPOINT over a new transaction:** a savepoint undoes only the part of the work after it, so Alice's debit is kept and the whole thing is still a single atomic transaction. A new transaction would commit the first part on its own (no longer atomic), and a full ROLLBACK would throw away the correct work too. Savepoints let a long transaction recover from one failed step without redoing the earlier steps.

---

## 3.5 Task 4: Isolation level demonstration

### Scenario A: READ COMMITTED

```text
-- products was reset to its initial data (Coke 2.50, Pepsi 3.00) so that the before/after is clear.
[Terminal 1]
BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN
SELECT * FROM products WHERE shop = 'Joe''s Shop';
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
(2 rows)
-- Terminal 1 waits; Terminal 2 now makes its changes and COMMITs.
[Terminal 2]
BEGIN;
BEGIN
DELETE FROM products WHERE shop = 'Joe''s Shop';
DELETE 2
INSERT INTO products (shop, product, price)
    VALUES ('Joe''s Shop', 'Fanta', 3.50);
INSERT 0 1
COMMIT;
COMMIT
[Terminal 1]
-- Re-run in Terminal 1 (still inside the same transaction):
SELECT * FROM products WHERE shop = 'Joe''s Shop';
 id |    shop    | product | price 
----+------------+---------+-------
  3 | Joe's Shop | Fanta   |  3.50
(1 row)

COMMIT;
COMMIT
```

### Scenario B: SERIALIZABLE

```text
-- products was reset again to Coke 2.50, Pepsi 3.00 (otherwise the scenario cannot be repeated).
[Terminal 1]
BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE;
BEGIN
SELECT * FROM products WHERE shop = 'Joe''s Shop';
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
(2 rows)
-- Terminal 1 waits; Terminal 2 makes the same changes and COMMITs.
[Terminal 2]
BEGIN;
BEGIN
DELETE FROM products WHERE shop = 'Joe''s Shop';
DELETE 2
INSERT INTO products (shop, product, price)
    VALUES ('Joe''s Shop', 'Fanta', 3.50);
INSERT 0 1
COMMIT;
COMMIT
[Terminal 1]
-- Re-run in Terminal 1 (same transaction):
SELECT * FROM products WHERE shop = 'Joe''s Shop';
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
(2 rows)

COMMIT;
COMMIT
-- (added) after Terminal 1 has finished its transaction it sees the new data:
SELECT * FROM products WHERE shop = 'Joe''s Shop';
 id |    shop    | product | price 
----+------------+---------+-------
  3 | Joe's Shop | Fanta   |  3.50
(1 row)
```

**a) Scenario A (READ COMMITTED):** before Terminal 2 commits, Terminal 1 sees **Coke 2.50 and Pepsi 3.00**. After Terminal 2 commits, the same query in the same transaction returns only **Fanta 3.50**. Each statement gets a fresh view of the committed data, so the same query returned different results inside one transaction.

**b) Scenario B (SERIALIZABLE):** Terminal 1 sees **Coke 2.50 and Pepsi 3.00 both times**, even after Terminal 2 committed. It sees Fanta only after its own transaction has ended.

**c) Difference:** READ COMMITTED takes a new snapshot for **each statement**, so committed changes from other transactions appear between two statements of the same transaction (non-repeatable reads and phantoms). SERIALIZABLE gives the **whole transaction one snapshot**, so the transaction behaves as if it ran alone, and it is the strictest level. The price is that when transactions conflict, PostgreSQL can abort one with a serialization error and the application must retry (not triggered here, because Terminal 1 only reads).

---

## 3.6 Task 5: Phantom read demonstration

```text
-- products reset to Coke 2.50, Pepsi 3.00.
[Terminal 1]
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN
SELECT MAX(price), MIN(price) FROM products
    WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 3.00 | 2.50
(1 row)
[Terminal 2]
BEGIN;
BEGIN
INSERT INTO products (shop, product, price)
    VALUES ('Joe''s Shop', 'Sprite', 4.00);
INSERT 0 1
COMMIT;
COMMIT
[Terminal 1]
SELECT MAX(price), MIN(price) FROM products
    WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 3.00 | 2.50
(1 row)

-- (added) the rows themselves:
SELECT * FROM products WHERE shop = 'Joe''s Shop' ORDER BY id;
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
(2 rows)

COMMIT;
COMMIT
-- (added) a new transaction does see Sprite:
SELECT MAX(price), MIN(price) FROM products
    WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 4.00 | 2.50
(1 row)
```

For contrast, the same scenario at READ COMMITTED:

```text
-- (added for contrast) same scenario with READ COMMITTED instead of REPEATABLE READ.
[Terminal 1]
BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN
SELECT MAX(price), MIN(price) FROM products
    WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 3.00 | 2.50
(1 row)
[Terminal 2]
BEGIN;
BEGIN
INSERT INTO products (shop, product, price)
    VALUES ('Joe''s Shop', 'Sprite', 4.00);
INSERT 0 1
COMMIT;
COMMIT
[Terminal 1]
SELECT MAX(price), MIN(price) FROM products
    WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 4.00 | 2.50
(1 row)

COMMIT;
COMMIT
```

**a) Does Terminal 1 see the new product?** **No.** In PostgreSQL at REPEATABLE READ, Terminal 1 got `max 3.00 / min 2.50` both times and did not see Sprite 4.00 until its transaction ended. At READ COMMITTED the second query returned `max 4.00`, so there the new row did appear. By the SQL standard, REPEATABLE READ is *allowed* to show it (that is what the lab table says), but PostgreSQL's REPEATABLE READ does not.

**b) Phantom read:** a transaction runs the same query (same condition) twice and gets a **different set of rows** because another transaction inserted (or deleted) rows matching the condition and committed in between. The new rows are the "phantoms".

**c) Which level prevents phantom reads:** by the standard only **SERIALIZABLE**. In PostgreSQL both **REPEATABLE READ** and **SERIALIZABLE** prevent them (observed above); READ COMMITTED does not.

---

## 3.7 Task 6: Dirty read demonstration

```text
-- products reset to Coke 2.50, Pepsi 3.00 and Fanta 3.50 (the UPDATE in the lab targets Fanta).
[Terminal 1]
BEGIN TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
BEGIN
-- (added) which level is this transaction using?
SHOW transaction_isolation;
 transaction_isolation 
-----------------------
 read uncommitted
(1 row)

SELECT * FROM products WHERE shop = 'Joe''s Shop' ORDER BY id;
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
  3 | Joe's Shop | Fanta   |  3.50
(3 rows)
[Terminal 2]
BEGIN;
BEGIN
UPDATE products SET price = 99.99
    WHERE product = 'Fanta';
UPDATE 1
-- (added) Terminal 2 sees its own uncommitted change:
SELECT * FROM products WHERE shop = 'Joe''s Shop' ORDER BY id;
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
  3 | Joe's Shop | Fanta   | 99.99
(3 rows)

-- Wait here (don't commit yet)
[Terminal 1]
-- Terminal 1, second read while Terminal 2 has an UNCOMMITTED update:
SELECT * FROM products WHERE shop = 'Joe''s Shop' ORDER BY id;
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
  3 | Joe's Shop | Fanta   |  3.50
(3 rows)
[Terminal 2]
ROLLBACK;
ROLLBACK
[Terminal 1]
-- Terminal 1, third read after Terminal 2 rolled back:
SELECT * FROM products WHERE shop = 'Joe''s Shop' ORDER BY id;
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
  3 | Joe's Shop | Fanta   |  3.50
(3 rows)

COMMIT;
COMMIT
```

**a) Did Terminal 1 see 99.99?** **No.** All three reads in Terminal 1 show Fanta at 3.50, although Terminal 2 had updated it to 99.99 (Terminal 2 itself saw 99.99). `SHOW transaction_isolation` says `read uncommitted`, but PostgreSQL treats READ UNCOMMITTED as READ COMMITTED, so dirty reads cannot happen. If it had been seen, it would be a problem because 99.99 was never committed: it was rolled back, so the application would have acted on a price that never existed.

**b) Dirty read:** reading data that another transaction has changed but **not yet committed**. If that transaction rolls back, the reader has used data that never officially existed.

**c) Why avoid READ UNCOMMITTED:** results can be based on changes that are later rolled back, which leads to wrong decisions, reports and money errors, and the data seen may be inconsistent. The benefit (fewer locks) rarely justifies that. PostgreSQL does not even implement it and gives READ COMMITTED instead.

---

## 4. Independent Exercises

### Exercise 1: transfer 200 from Bob to Wally only if Bob has enough money

The function checks the balance (locking Bob's row with `FOR UPDATE` so nobody can change it between the check and the update), raises an exception if the transfer is not possible, and otherwise does both UPDATEs. An exception aborts the transaction, so nothing is applied on failure.

```text
[psql]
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
CREATE FUNCTION
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice |  800.00
  2 | Bob   |  600.00
  3 | Wally |  850.00
(3 rows)
```

Success case (Bob has 600.00):

```text
[psql]
-- Bob has 600.00, so the transfer of 200 succeeds:
BEGIN;
BEGIN
SELECT transfer_funds('Bob', 'Wally', 200.00);
 transfer_funds 
----------------
 
(1 row)

COMMIT;
COMMIT
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice |  800.00
  2 | Bob   |  400.00
  3 | Wally | 1050.00
(3 rows)
```

Failure cases (insufficient funds, unknown account):

```text
[psql]
-- Bob now has 400.00, so a transfer of 5000 must fail and change nothing:
BEGIN;
BEGIN
SELECT transfer_funds('Bob', 'Wally', 5000.00);
ERROR:  Insufficient funds: Bob has 400.00, needs 5000.00
CONTEXT:  PL/pgSQL function transfer_funds(character varying,character varying,numeric) line 21 at RAISE
-- after the error the transaction is aborted; any further command is refused:
SELECT * FROM accounts ORDER BY id;
ERROR:  current transaction is aborted, commands ignored until end of transaction block
ROLLBACK;
ROLLBACK
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice |  800.00
  2 | Bob   |  400.00
  3 | Wally | 1050.00
(3 rows)

-- unknown account:
BEGIN;
BEGIN
SELECT transfer_funds('Bob', 'Nobody', 10.00);
ERROR:  Account Nobody does not exist
CONTEXT:  PL/pgSQL function transfer_funds(character varying,character varying,numeric) line 17 at RAISE
ROLLBACK;
ROLLBACK
SELECT * FROM accounts ORDER BY id;
 id | name  | balance 
----+-------+---------
  1 | Alice |  800.00
  2 | Bob   |  400.00
  3 | Wally | 1050.00
(3 rows)
```

Bob 600 → 400 and Wally 850 → 1050 on success. On failure the balances stay exactly the same. Note that after the error the transaction is in an aborted state: commands are refused (`current transaction is aborted`) until `ROLLBACK`.

### Exercise 2: multiple savepoints

```text
-- products reset to Coke 2.50, Pepsi 3.00 before the exercise.
[psql]
BEGIN;
BEGIN
INSERT INTO products (shop, product, price) VALUES ('Joe''s Shop', 'Lemonade', 2.00);
INSERT 0 1
SELECT * FROM products ORDER BY id;
 id |    shop    | product  | price 
----+------------+----------+-------
  1 | Joe's Shop | Coke     |  2.50
  2 | Joe's Shop | Pepsi    |  3.00
  3 | Joe's Shop | Lemonade |  2.00
(3 rows)

SAVEPOINT sp1;
SAVEPOINT
UPDATE products SET price = 2.75 WHERE product = 'Lemonade';
UPDATE 1
SELECT * FROM products ORDER BY id;
 id |    shop    | product  | price 
----+------------+----------+-------
  1 | Joe's Shop | Coke     |  2.50
  2 | Joe's Shop | Pepsi    |  3.00
  3 | Joe's Shop | Lemonade |  2.75
(3 rows)

SAVEPOINT sp2;
SAVEPOINT
DELETE FROM products WHERE product = 'Lemonade';
DELETE 1
SELECT * FROM products ORDER BY id;
 id |    shop    | product | price 
----+------------+---------+-------
  1 | Joe's Shop | Coke    |  2.50
  2 | Joe's Shop | Pepsi   |  3.00
(2 rows)

ROLLBACK TO sp1;
ROLLBACK
SELECT * FROM products ORDER BY id;
 id |    shop    | product  | price 
----+------------+----------+-------
  1 | Joe's Shop | Coke     |  2.50
  2 | Joe's Shop | Pepsi    |  3.00
  3 | Joe's Shop | Lemonade |  2.00
(3 rows)

COMMIT;
COMMIT
SELECT * FROM products ORDER BY id;
 id |    shop    | product  | price 
----+------------+----------+-------
  1 | Joe's Shop | Coke     |  2.50
  2 | Joe's Shop | Pepsi    |  3.00
  3 | Joe's Shop | Lemonade |  2.00
(3 rows)
```

**Final state of `products`:** Coke 2.50, Pepsi 3.00, **Lemonade 2.00**. `ROLLBACK TO sp1` undid the DELETE and the price UPDATE (both happened after `sp1`) and also removed `sp2`. The INSERT happened before `sp1`, so it was kept and committed.

### Exercise 3: two users withdraw from the same account

Carol has 100.00 and each user wants to withdraw 80.00, so **only one** withdrawal should succeed.

**S1. READ COMMITTED, naive code** (read the balance, check it, write back the computed value):

```text
-- Carol has 100.00. Each user wants to withdraw 80.00. The application reads the balance, checks it, and writes back the computed value (100 - 80 = 20).
[User 1]
BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN
SELECT balance FROM shared_account WHERE id = 1;
 balance 
---------
  100.00
(1 row)
[User 2]
BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN
SELECT balance FROM shared_account WHERE id = 1;
 balance 
---------
  100.00
(1 row)
[User 1]
-- 100 >= 80, ok: the app computes 100 - 80 = 20
UPDATE shared_account SET balance = 20.00 WHERE id = 1;
UPDATE 1
COMMIT;
COMMIT
[User 2]
-- User 2 also saw 100 and computes 100 - 80 = 20
UPDATE shared_account SET balance = 20.00 WHERE id = 1;
UPDATE 1
COMMIT;
COMMIT
SELECT * FROM shared_account;
 id | owner | balance 
----+-------+---------
  1 | Carol |   20.00
(1 row)
```

Both users got their money (160.00 paid out) but the balance fell by only 80.00: a **lost update**. READ COMMITTED does not protect against it.

**S2. REPEATABLE READ, same code:**

```text
-- Same naive application code, isolation level REPEATABLE READ. Carol has 100.00.
[User 1]
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN
SELECT balance FROM shared_account WHERE id = 1;
 balance 
---------
  100.00
(1 row)
[User 2]
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN
SELECT balance FROM shared_account WHERE id = 1;
 balance 
---------
  100.00
(1 row)
[User 1]
UPDATE shared_account SET balance = 20.00 WHERE id = 1;
UPDATE 1
COMMIT;
COMMIT
[User 2]
UPDATE shared_account SET balance = 20.00 WHERE id = 1;
ERROR:  could not serialize access due to concurrent update
COMMIT;
ROLLBACK
[User 2]
ROLLBACK;
WARNING:  there is no transaction in progress
ROLLBACK
-- the application retries User 2's withdrawal in a NEW transaction:
[User 2]
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN
SELECT balance FROM shared_account WHERE id = 1;
 balance 
---------
   20.00
(1 row)

-- 20 < 80: the application now refuses the withdrawal
ROLLBACK;
ROLLBACK
SELECT * FROM shared_account;
 id | owner | balance 
----+-------+---------
  1 | Carol |   20.00
(1 row)
```

**S3. SERIALIZABLE, same code:**

```text
-- Same naive application code, isolation level SERIALIZABLE. Carol has 100.00.
[User 1]
BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE;
BEGIN
SELECT balance FROM shared_account WHERE id = 1;
 balance 
---------
  100.00
(1 row)
[User 2]
BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE;
BEGIN
SELECT balance FROM shared_account WHERE id = 1;
 balance 
---------
  100.00
(1 row)
[User 1]
UPDATE shared_account SET balance = 20.00 WHERE id = 1;
UPDATE 1
COMMIT;
COMMIT
[User 2]
UPDATE shared_account SET balance = 20.00 WHERE id = 1;
ERROR:  could not serialize access due to concurrent update
COMMIT;
ROLLBACK
[User 2]
ROLLBACK;
WARNING:  there is no transaction in progress
ROLLBACK
-- the application retries User 2's withdrawal in a NEW transaction:
[User 2]
BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE;
BEGIN
SELECT balance FROM shared_account WHERE id = 1;
 balance 
---------
   20.00
(1 row)

-- 20 < 80: the application now refuses the withdrawal
ROLLBACK;
ROLLBACK
SELECT * FROM shared_account;
 id | owner | balance 
----+-------+---------
  1 | Carol |   20.00
(1 row)
```

In S2 and S3 the second user's UPDATE failed with `could not serialize access due to concurrent update`. (The `COMMIT` that follows the error acts as `ROLLBACK`, because the transaction is aborted, and the extra `ROLLBACK` only prints a warning.) The application must **retry**; on retry it reads 20.00 and correctly refuses.

**S4. READ COMMITTED with `SELECT ... FOR UPDATE`:**

```text
-- READ COMMITTED, but the read uses SELECT ... FOR UPDATE (locks the row). Carol has 100.00.
[User 1]
BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN
SELECT balance FROM shared_account WHERE id = 1 FOR UPDATE;
 balance 
---------
  100.00
(1 row)
[User 2]
BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN
[User 2]
SELECT balance FROM shared_account WHERE id = 1 FOR UPDATE;
   <-- this session is now WAITING (blocked by the other terminal)
[User 1]
-- 100 >= 80, withdraw
UPDATE shared_account SET balance = balance - 80.00 WHERE id = 1;
UPDATE 1
COMMIT;
COMMIT
[User 2 (resumed)]
 balance 
---------
   20.00
(1 row)
[User 2]
-- 20 < 80: the application refuses the withdrawal
ROLLBACK;
ROLLBACK
SELECT * FROM shared_account;
 id | owner | balance 
----+-------+---------
  1 | Carol |   20.00
(1 row)
```

**S5. READ COMMITTED with one atomic conditional UPDATE:**

```text
-- READ COMMITTED, with a single atomic conditional UPDATE (no separate read). Carol has 100.00.
[User 1]
BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN
UPDATE shared_account SET balance = balance - 80.00
 WHERE id = 1 AND balance >= 80.00;
UPDATE 1
[User 2]
BEGIN TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN
[User 2]
UPDATE shared_account SET balance = balance - 80.00
 WHERE id = 1 AND balance >= 80.00;
   <-- this session is now WAITING (blocked by the other terminal)
[User 1]
COMMIT;
COMMIT
[User 2 (resumed)]
UPDATE 0
[User 2]
COMMIT;
COMMIT
SELECT * FROM shared_account;
 id | owner | balance 
----+-------+---------
  1 | Carol |   20.00
(1 row)
```

**Summary**

| Scenario | What happened | Correct? |
|---|---|---|
| S1 READ COMMITTED, naive | both succeed, balance 20.00 (lost update, 80.00 too much paid out) | **No** |
| S2 REPEATABLE READ, naive | second user gets a serialization error; retry reads 20.00 and refuses | Yes (needs retry logic) |
| S3 SERIALIZABLE, naive | same as S2 | Yes (needs retry logic) |
| S4 READ COMMITTED + `FOR UPDATE` | second user **waits**, then reads 20.00 and refuses | Yes (no retry, some waiting) |
| S5 READ COMMITTED + conditional UPDATE | second UPDATE matches 0 rows | Yes (simplest and safest) |

**Conclusion of the exercise:** the isolation level alone matters only when the code reads and writes in separate steps. Higher levels (REPEATABLE READ, SERIALIZABLE) detect the conflict and abort one transaction. At READ COMMITTED correctness comes from locking the row (`FOR UPDATE`) or from a single atomic UPDATE with the condition `balance >= amount`.

### Exercise 4: Sally sees MAX < MIN

Relation `Sells(shop, product, price)`: Joe's Shop sells Coke 2.50 and Pepsi 3.00. Joe replaces his menu with Fanta 3.50. Sally runs two queries: MAX, then MIN.

**1. The problem, nobody uses transactions:**

```text
-- Sells(shop, product, price): Joe's Shop sells Coke 2.50 and Pepsi 3.00. Joe replaces his menu with Fanta 3.50. Nobody uses transactions (every statement auto-commits).
[Sally]
SELECT MAX(price) FROM sells WHERE shop = 'Joe''s Shop';
 max  
------
 3.00
(1 row)
[Joe]
DELETE FROM sells WHERE shop = 'Joe''s Shop';
DELETE 2
INSERT INTO sells VALUES ('Joe''s Shop', 'Fanta', 3.50);
INSERT 0 1
[Sally]
SELECT MIN(price) FROM sells WHERE shop = 'Joe''s Shop';
 min  
------
 3.50
(1 row)
```

Sally's two answers, **MAX = 3.00 and MIN = 3.50**, are impossible for a single state of the table: MAX can never be less than MIN. Sally's MAX came from the old menu and her MIN from the new one. A second variant: if her query lands between Joe's DELETE and INSERT, the shop looks empty:

```text
-- Variant: Sally's query lands between Joe's two statements (still no transactions).
[Joe]
DELETE FROM sells WHERE shop = 'Joe''s Shop';
DELETE 2
[Sally]
SELECT MAX(price), MIN(price) FROM sells WHERE shop = 'Joe''s Shop';
 max | min 
-----+-----
     |    
(1 row)
[Joe]
INSERT INTO sells VALUES ('Joe''s Shop', 'Fanta', 3.50);
INSERT 0 1
```

**2. Fix, part 1: Joe uses a transaction.** This removes the "empty shop" state (Joe's DELETE+INSERT become one atomic change, and during it Sally sees the old complete menu: `3.00 / 2.50`). But Sally's two separate statements can still straddle Joe's commit:

```text
-- Fix, part 1: Joe wraps DELETE+INSERT in one transaction. Sally still runs two separate auto-commit statements.
[Sally]
SELECT MAX(price) FROM sells WHERE shop = 'Joe''s Shop';
 max  
------
 3.00
(1 row)
[Joe]
BEGIN;
BEGIN
DELETE FROM sells WHERE shop = 'Joe''s Shop';
DELETE 2
INSERT INTO sells VALUES ('Joe''s Shop', 'Fanta', 3.50);
INSERT 0 1
[Sally]
-- while Joe's transaction is still open Sally sees the OLD, complete menu:
SELECT MAX(price), MIN(price) FROM sells WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 3.00 | 2.50
(1 row)
[Joe]
COMMIT;
COMMIT
[Sally]
SELECT MIN(price) FROM sells WHERE shop = 'Joe''s Shop';
 min  
------
 3.50
(1 row)
```

MAX 3.00 and MIN 3.50 again, so Joe's transaction alone is **not enough**.

**3. Fix, part 2: Sally also uses a transaction** (both queries in one REPEATABLE READ transaction, so they use one snapshot):

```text
-- Fix, part 2: Joe uses a transaction AND Sally runs both queries inside one REPEATABLE READ transaction.
[Sally]
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN
SELECT MAX(price) FROM sells WHERE shop = 'Joe''s Shop';
 max  
------
 3.00
(1 row)
[Joe]
BEGIN;
BEGIN
DELETE FROM sells WHERE shop = 'Joe''s Shop';
DELETE 2
INSERT INTO sells VALUES ('Joe''s Shop', 'Fanta', 3.50);
INSERT 0 1
COMMIT;
COMMIT
[Sally]
SELECT MIN(price) FROM sells WHERE shop = 'Joe''s Shop';
 min  
------
 2.50
(1 row)

COMMIT;
COMMIT
-- Sally's NEXT transaction sees Joe's new menu:
SELECT MAX(price), MIN(price) FROM sells WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 3.50 | 3.50
(1 row)
```

Now Sally gets MAX 3.00 and MIN 2.50: consistent (both from the old menu). Her **next** transaction sees Joe's new menu (3.50 / 3.50).

**Alternative:** ask for both values in a single statement. One statement always uses one snapshot, even at READ COMMITTED:

```text
-- Alternative fix: ask for MAX and MIN in ONE statement (one statement always uses one snapshot, even in READ COMMITTED).
[Joe]
BEGIN;
BEGIN
DELETE FROM sells WHERE shop = 'Joe''s Shop';
DELETE 2
INSERT INTO sells VALUES ('Joe''s Shop', 'Fanta', 3.50);
INSERT 0 1
[Sally]
SELECT MAX(price), MIN(price) FROM sells WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 3.00 | 2.50
(1 row)
[Joe]
COMMIT;
COMMIT
[Sally]
SELECT MAX(price), MIN(price) FROM sells WHERE shop = 'Joe''s Shop';
 max  | min  
------+------
 3.50 | 3.50
(1 row)
```

---

## 5. Self-Assessment Questions

**1. Explain each ACID property with a practical example.**
- **Atomicity:** a bank transfer either debits and credits, or does nothing (Task 1; the crash demo kept 1500.00 total).
- **Consistency:** constraints and rules always hold: for example `NOT NULL`, primary keys, and the rule that a transfer cannot overdraw an account (Exercise 1). The database moves from one valid state to another.
- **Isolation:** concurrent transactions do not see each other's unfinished work (Task 4B: Terminal 1 did not see Terminal 2's changes).
- **Durability:** once `COMMIT` returned, the data survives a crash or power failure (PostgreSQL writes the commit to the write-ahead log).

**2. Difference between COMMIT and ROLLBACK.** `COMMIT` makes all changes of the transaction permanent and visible to others. `ROLLBACK` discards all changes since `BEGIN`, as if nothing happened (Task 1 vs Task 2).

**3. When to use a SAVEPOINT instead of a full ROLLBACK?** When only part of a long transaction failed and the earlier work should be kept: for example one optional step of a multi-step operation fails, or in a batch import where one bad row should be skipped (Task 3, Exercise 2).

**4. Compare the four isolation levels.**

| Level | Dirty read | Non-repeatable read | Phantom read | Notes in PostgreSQL |
|---|---|---|---|---|
| READ UNCOMMITTED | allowed by the standard | allowed | allowed | treated as READ COMMITTED |
| READ COMMITTED (default) | no | allowed | allowed | new snapshot per statement |
| REPEATABLE READ | no | no | allowed by the standard | one snapshot per transaction, no phantoms in PostgreSQL |
| SERIALIZABLE | no | no | no | strictest; conflicts cause serialization errors and retries |

**5. What is a dirty read and which level allows it?** Reading another transaction's uncommitted changes. READ UNCOMMITTED allows it in the standard; PostgreSQL never does it (Task 6).

**6. Non-repeatable read, with an example.** Reading the same row twice in one transaction and getting different values because another transaction committed a change in between. Example: T1 reads Alice's balance 900.00; T2 transfers 100.00 from Alice and commits; T1 reads again and gets 800.00. Allowed at READ COMMITTED (see Task 4A, where the same query returned different results).

**7. What is a phantom read? Which levels prevent it?** The same query returns a different **set of rows** because another transaction inserted or deleted matching rows and committed (Task 5, READ COMMITTED contrast: max became 4.00). By the standard only SERIALIZABLE prevents it; in PostgreSQL REPEATABLE READ and SERIALIZABLE both do.

**8. Why choose READ COMMITTED over SERIALIZABLE in a high-traffic application?** It has less overhead, no serialization failures to retry, and less waiting, so throughput is higher. It is enough when each statement is correct on its own or when conflicts are handled explicitly (`FOR UPDATE`, atomic conditional UPDATE: Exercise 3, S4 and S5). SERIALIZABLE needs retry logic everywhere and tracks dependencies.

**9. How do transactions keep the database consistent during concurrent access?** Atomicity prevents half-applied changes; isolation gives each transaction a consistent view and stops it from reading unfinished work (Exercise 4 fixed Sally's inconsistent MAX/MIN with one snapshot); locks and conflict detection serialize conflicting writers (Exercise 3); constraints are checked on every change.

**10. What happens to uncommitted changes if the database crashes?** They are lost: on restart, recovery from the write-ahead log replays committed transactions and discards uncommitted ones, so the data returns to the last committed state. The crash demo in Task 1(c) showed this: Alice stayed at 1000.00 after the crash.

---

## 6. Conclusion

A transaction groups several statements into one logical unit with ACID guarantees. `BEGIN` / `COMMIT` / `ROLLBACK` control that unit, and savepoints allow partial rollback inside it. The demonstrations showed that without a transaction a crash can destroy money (1400.00 instead of 1500.00), while with a transaction the unfinished work is undone. Isolation levels trade strictness for concurrency: READ COMMITTED sees other transactions' commits between statements, REPEATABLE READ and SERIALIZABLE keep one snapshot for the transaction. PostgreSQL goes further than the SQL standard: READ UNCOMMITTED is the same as READ COMMITTED (no dirty reads) and REPEATABLE READ has no phantoms, so the behaviour must be checked on the real system, not taken only from the standard's table. The concurrent-withdrawal and Sally/Joe exercises showed that atomic changes and consistent reads need the right tools: transactions on the writing side, one snapshot (or a single statement) on the reading side, and either row locks, conditional updates, or retry logic when two transactions modify the same data.
