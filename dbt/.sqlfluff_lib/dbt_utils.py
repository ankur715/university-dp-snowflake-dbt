"""Lint-time stub for the dbt_utils macros used in models (sqlfluff jinja templater only)."""


def date_spine(datepart, start_date, end_date):  # noqa: D103 - mirrors dbt_utils signature
    return (
        "select dateadd(day, seq4(), " + str(start_date) + ") as date_day "
        "from table(generator(rowcount => 4018))"
    )
