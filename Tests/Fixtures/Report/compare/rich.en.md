# Comparison of two versions of a workbook

> This report holds data from the workbooks: values, formulas, texts and the names of sheets and files. Look through it before you send it to anyone.

- Old version: a\_1.xlsx (12.3 KB)
- New version: b.xlsx (12.3 KB)

**27 changes found**

10 cells, 5 rows, 1 column, 4 sheets, 1 note, 1 merged area, 1 name, formatting of 1 cell, charts, macros

340 more cells were recalculated: the formulas are the same, the results are different

Many rows are almost the same. Some edits may be shown as one row removed and another added.

Not compared: formatting of parts of a text within a cell, column widths and row heights, page margins and orientation, the look and position of charts and images, which rows and columns are hidden, the places of hyperlinks and shapes, the cells that links inside the workbook lead to, the size of array formula areas, the filtered area of a sheet and filters inside tables, the captions of buttons and other controls, the areas covered by conditional formatting and data validation.

## Смета 2027 (was “Смета”)

20 changes: 10 cells, 5 rows, 1 column, sheet name, 1 note, 1 merged area, formatting of 1 cell

| Place | What changed | Before | After | Where it is |
| --- | --- | --- | --- | --- |
| Sheet | Sheet renamed | Смета | Смета 2027 |  |
| C5 | Value changed | 1250 | 1300.5 | Кабель ВВГ 3×2,5 · Цена |
| C9 (was C8) | Value changed | 20% | 22% | НДС · Ставка |
| B2 | Value changed | 2026-12-26 | 2027-01-26 | Срок сдачи |
| A6 | Only spaces or line breaks changed | “Иванов И. И.” | “Иванов И. И. ” | Ответственный |
| D7 | Value changed | “1250” (text) | 1250 | Монтаж · Сумма |
| D20 (was D18) | Formula changed | =SUM(D5:D17) (result: 180,000) | =SUM(D5:D19)\*1.05 (result: 192,500) | Итого · Сумма |
| D12 | Formula replaced with a number | =B12\*C12 (result: 1250) | 1250 | Труба · Сумма |
| D13 | Value replaced with a formula | 900 | =B13\*C13 (result: 950) | Уголок · Сумма |
| E14 | Empty cell filled in |  | согласовано | Щит · Примечание |
| E15 | Cell cleared | уточнить |  | Лоток · Примечание |
| Rows 10–11 | Rows added |  | Кабель-канал · м · 40 · 85.5; Дюбель · шт · 200 · 3 |  |
| Row 30 of the old version | Row removed | Автомат С16 · шт · 12 |  |  |
| Row 31 of the old version | Row removed | УЗО · шт · 2 |  |  |
| Row 25 (was 14) | Row moved |  |  | Доставка · 5000 |
| Column F | Column added |  | Поставщик · ООО «Свет» |  |
| C5 | Note added |  | Цена с 1 января |  |
| A1:F1 | Cells merged |  |  |  |
| B16 | Formatting changed |  |  | Гофра · Кол-во |

### Recalculated

| Place | What changed | Before | After | Where it is |
| --- | --- | --- | --- | --- |
| D21 (was D19) | Same formula, another result | 36,000 | 42,350 | НДС · Сумма |

338 more recalculated cells are not listed

## Справочник

2 changes: sheet position, sheet visibility

| Place | What changed | Before | After | Where it is |
| --- | --- | --- | --- | --- |
| Sheet | Sheet moved | position 3 | position 2 |  |
| Sheet | Sheet visibility changed | visible | hidden |  |

## Акты (new sheet)

The sheet is new

| Place | What changed | Before | After | Where it is |
| --- | --- | --- | --- | --- |
| Sheet | Sheet added |  | Акты |  |

## Итоги

No edits, 1 cell was recalculated

### Recalculated

| Place | What changed | Before | After | Where it is |
| --- | --- | --- | --- | --- |
| B3 | Same formula, another result | 1 | \#REF! |  |

## Черновик (removed sheet)

The new version does not have this sheet

| Place | What changed | Before | After | Where it is |
| --- | --- | --- | --- | --- |
| Sheet | Sheet removed | Черновик |  |  |

## The whole workbook

3 changes: 1 name, charts, macros

| Place | What changed | Before | After | Where it is |
| --- | --- | --- | --- | --- |
| Курс | Name changed | =Справочник!$B$2 | =Справочник!$B$3 |  |
| Charts | Charts changed. We do not show what exactly: compare by eye |  |  |  |
| Macros | Macros added |  |  |  |

Sheets without changes: Реквизиты

Of charts, images, macros, hyperlinks and the like, the section “The whole workbook” only says that they changed.
