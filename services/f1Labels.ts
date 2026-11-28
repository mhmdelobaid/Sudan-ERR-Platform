// Readable labels for F1s on the F2 and working-group screens (bugs from the 18 Nov 2026 full chain run).

/** Card title: the F1's name, or else the start of its objectives (F1s sent from the form usually have no name). */
export function projectTitle(name?: string | null, objectives?: string | null, max = 90): string {
    const n = (name || '').trim();
    if (n) return n;
    const o = (objectives || '').replace(/\s+/g, ' ').trim();
    if (!o) return '—';
    return o.length > max ? `${o.slice(0, max).trimEnd()}…` : o;
}

type I18nLike = { language?: string; getResource: (lng: string, ns: string, key: string) => unknown };

/**
 * Expense categories are stored in English only (expense_categories.expense_name).
 * Show them in the reader's language using the F1 form's own translations (fill-form.json → categories).
 */
export function expenseLabel(name: string | null | undefined, i18n: I18nLike): string {
    if (!name) return '';
    const lng = String(i18n.language || 'en').split('-')[0];
    const cats = i18n.getResource(lng, 'fillForm', 'categories') as Record<string, string> | undefined;
    const v = cats && cats[name];
    return typeof v === 'string' && v ? v : name;
}
