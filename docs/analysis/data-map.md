# Карта данных

Примеры иллюстрируют типы полей. Дополнительные поля карточек и справочников заполняются при наличии подтверждённого источника. Уникальность для `source_sheet` и `source_row` проверяется совместно. Для неизвестных клиентов, категорий и других отсутствующих атрибутов применяется `NULL` согласно DDL.

| Источник данных | Сущность | Атрибут | Тип данных | Пример значения | Обязательное | Уникальное | Примечание |
| --- | --- | --- | --- | --- | --- | --- | --- |
| PostgreSQL | `countries` | `country_id` | `integer` | 1 | Да | Да | Коммерческие данные; PK |
| Country | `countries` | `country_name` | `varchar(100)` | United Kingdom | Да | Да | Открытые справочные данные |
| Справочное обогащение | `countries` | `country_code` | `char(2)` | GB | Нет | Да | Открытые справочные данные |
| PostgreSQL | `countries` | `created_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебный атрибут |
| PostgreSQL | `product_categories` | `category_id` | `integer` | 1 | Да | Да | Коммерческие данные; PK |
| Новый справочник | `product_categories` | `category_name` | `varchar(100)` | Декор | Да | Да | Открытые справочные данные |
| PostgreSQL | `product_categories` | `created_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебный атрибут |
| Customer ID | `customers` | `customer_id` | `integer` | 13085 | Да | Да | ПДн, исходный идентификатор; PK |
| Новая карточка клиента | `customers` | `customer_name` | `bytea` | Шифротекст | Нет | Нет | ПДн, шифротекст |
| Новая карточка клиента | `customers` | `email` | `bytea` | Шифротекст | Нет | Нет | ПДн, шифротекст |
| Справочник по Country | `customers` | `country_id` | `integer` | 1 | Нет | Нет | Коммерческие данные; FK → `countries` |
| Новая карточка клиента | `customers` | `registration_date` | `date` | 2011-01-02 | Нет | Нет | ПДн при привязке к профилю |
| PostgreSQL | `customers` | `customer_hash` | `uuid` | 3caeb9f0-56a2-4e16-bd5a-06766401ff2d | Да | Да | Псевдоним в аналитике |
| PostgreSQL | `customers` | `created_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебный атрибут |
| StockCode | `products` | `stock_code` | `varchar(20)` | 85123A | Да | Да | Справочник / коммерческие данные; PK |
| Description | `products` | `product_name` | `varchar(255)` | WHITE HANGING HEART T-LIGHT HOLDER | Нет | Нет | Справочник / коммерческие данные |
| Справочник категорий | `products` | `category_id` | `integer` | 1 | Нет | Нет | Коммерческие данные; FK → `product_categories` |
| Price | `products` | `unit_price` | `numeric(10, 4)` | 6.9500 | Да | Нет | Коммерческие данные, GBP |
| Новый каталог | `products` | `is_active` | `boolean` | true | Да | Нет | Коммерческие данные |
| PostgreSQL | `products` | `created_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебный атрибут |
| Invoice | `invoices` | `invoice_no` | `text` | 489434 | Да | Да | Коммерческие данные; PK |
| Invoice | `invoices` | `source_invoice_no` | `text` | 489434 | Да | Нет | Служебное происхождение номера счёта |
| Customer ID | `invoices` | `customer_id` | `integer` | 13085 | Нет | Нет | ПДн, исходный идентификатор; FK → `customers` |
| InvoiceDate | `invoices` | `invoice_date` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Коммерческие данные, раннее время строк счёта |
| Справочник по Country | `invoices` | `country_id` | `integer` | 1 | Нет | Нет | Коммерческие данные; FK → `countries` |
| Invoice + правило импорта | `invoices` | `invoice_status` | `varchar(20)` | COMPLETED | Да | Нет | Коммерческие данные |
| PostgreSQL | `invoices` | `created_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебный атрибут |
| PostgreSQL | `invoice_items` | `invoice_item_id` | `bigint` | 1 | Да | Да | Коммерческие данные; PK |
| Invoice | `invoice_items` | `invoice_no` | `text` | 489434 | Да | Нет | Коммерческие данные; FK → `invoices` |
| StockCode | `invoice_items` | `stock_code` | `varchar(20)` | 85123A | Да | Нет | Справочник / коммерческие данные; FK → `products` |
| Quantity | `invoice_items` | `quantity` | `integer` | 12 | Да | Нет | Коммерческие данные |
| Price | `invoice_items` | `unit_price` | `numeric(10, 4)` | 6.9500 | Да | Нет | Коммерческие данные, GBP |
| Вычисляется | `invoice_items` | `line_total` | `numeric(21, 4)` | 83.4000 | Да | Нет | Коммерческие данные, сумма со знаком |
| Лист XLSX | `invoice_items` | `source_sheet` | `text` | Year 2009-2010 | Нет | Нет | Служебное происхождение строки; уникальность пары |
| Строка XLSX | `invoice_items` | `source_row` | `integer` | 2 | Нет | Нет | Служебное происхождение строки; уникальность пары |
| InvoiceDate | `invoice_items` | `source_invoice_date` | `timestamptz` | 2010-12-01 09:00+00 | Нет | Нет | История операции; часовой пояс Europe/London |
| PostgreSQL | `invoice_items` | `created_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебный атрибут |
| PostgreSQL | `returns` | `return_id` | `bigint` | 1 | Да | Да | Коммерческие данные; PK |
| Исходная позиция | `returns` | `invoice_item_id` | `bigint` | 1 | Да | Да | Коммерческие данные; FK → `invoice_items` |
| Из шапки счёта | `returns` | `invoice_no` | `text` | C489449 | Да | Нет | Коммерческие данные; FK → `invoices` |
| Из позиции книги | `returns` | `stock_code` | `varchar(20)` | 85123A | Да | Нет | Справочник / коммерческие данные; FK → `products` |
| Из шапки счёта | `returns` | `customer_id` | `integer` | 13085 | Нет | Нет | ПДн, исходный идентификатор; FK → `customers` |
| Дата позиции/счёта | `returns` | `return_date` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Коммерческие данные |
| Из позиции книги | `returns` | `quantity` | `bigint` | 12 | Да | Нет | Коммерческие данные |
| Новая запись о возврате | `returns` | `return_reason` | `varchar(255)` | Повреждение | Нет | Нет | Коммерческие данные; возможны ПДн в тексте |
| PostgreSQL | `returns` | `created_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебный атрибут |
| PostgreSQL | `sales_fact` | `sale_id` | `bigint` | 1 | Да | Да | Коммерческие данные; PK |
| Исходная позиция | `sales_fact` | `invoice_item_id` | `bigint` | 1 | Да | Да | Коммерческие данные; FK → `invoice_items` |
| Из шапки счёта | `sales_fact` | `invoice_no` | `text` | 489434 | Да | Нет | Коммерческие данные; FK → `invoices` |
| Из позиции книги | `sales_fact` | `stock_code` | `varchar(20)` | 85123A | Да | Нет | Справочник / коммерческие данные; FK → `products` |
| Из шапки счёта | `sales_fact` | `customer_id` | `integer` | 13085 | Нет | Нет | ПДн, исходный идентификатор; FK → `customers` |
| Из шапки счёта | `sales_fact` | `country_id` | `integer` | 1 | Нет | Нет | Коммерческие данные; FK → `countries` |
| Дата позиции/счёта | `sales_fact` | `sale_date` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Коммерческие данные |
| Из позиции книги | `sales_fact` | `quantity` | `integer` | 12 | Да | Нет | Коммерческие данные |
| Из позиции книги | `sales_fact` | `unit_price` | `numeric(10, 4)` | 6.9500 | Да | Нет | Коммерческие данные, GBP |
| Вычисляется | `sales_fact` | `total_amount` | `numeric(21, 4)` | 83.4000 | Да | Нет | Коммерческие данные, GBP |
| PostgreSQL | `sales_fact` | `created_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебный атрибут |
| PostgreSQL | `audit_log` | `audit_id` | `bigint` | 1 | Да | Да | Служебные данные аудита; PK |
| Триггер аудита | `audit_log` | `table_name` | `varchar(100)` | invoices | Да | Нет | Служебные данные аудита |
| Триггер аудита | `audit_log` | `record_id` | `text` | 489434 | Да | Нет | Служебные данные аудита |
| Триггер аудита | `audit_log` | `operation` | `varchar(10)` | UPDATE | Да | Нет | Служебные данные аудита |
| Триггер аудита | `audit_log` | `changed_at` | `timestamptz` | 2010-12-01 09:00+00 | Да | Нет | Служебные данные аудита |
| Триггер аудита | `audit_log` | `changed_by` | `name` | sales_operator | Да | Нет | Служебные данные аудита |
| Триггер аудита | `audit_log` | `session_user_name` | `name` | operator_demo | Да | Нет | Служебные данные аудита |
| Триггер аудита | `audit_log` | `old_data` | `jsonb` | {} | Нет | Нет | Служебные данные аудита |
| Триггер аудита | `audit_log` | `new_data` | `jsonb` | {} | Нет | Нет | Служебные данные аудита |
