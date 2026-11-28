{#
    Parse a free-text legacy date. Tries, in order:
        YYYY-MM-DD   (ISO, most rows)
        MM/DD/YYYY   (US screen entry)
        DD-MON-YYYY  (Oracle default NLS_DATE_FORMAT, e.g. 04-MAR-1999)
        YYYYMMDD     (flat-file feeds)
    Anything unparseable ('0000-00-00', 'N/A', '1999-02-30') or outside [min_date, max_date]
    becomes null.

    Oracle equivalent: a CASE over VALIDATE_CONVERSION(col AS DATE, 'fmt') (12.2+)
    SQL Server:        COALESCE(TRY_CONVERT(date, col, 23), TRY_CONVERT(date, col, 101), ...)
#}
{% macro parse_legacy_date(column, min_date='1900-01-02', max_date='2100-12-31') -%}
    {%- set parsed -%}
        coalesce(
            try_to_date(trim({{ column }}), 'YYYY-MM-DD'),
            try_to_date(trim({{ column }}), 'MM/DD/YYYY'),
            try_to_date(trim({{ column }}), 'DD-MON-YYYY'),
            try_to_date(trim({{ column }}), 'YYYYMMDD')
        )
    {%- endset -%}
    iff({{ parsed }} between '{{ min_date }}'::date and '{{ max_date }}'::date, {{ parsed }}, null)
{%- endmacro %}
