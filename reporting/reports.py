"""Arabic period reports, rendered locally without network resources."""
import json
import os
from datetime import datetime
from zoneinfo import ZoneInfo
from fpdf import FPDF


# The four judgements, in Arabic, for the PDF. Kept beside the renderer rather
# than imported from the pipeline: the reporting service is a separate image
# and must render a report even when it cannot import pipeline code.
INFORMATION_TYPES_AR = {
    'credential_pair': 'بيانات دخول (اسم مستخدم وكلمة مرور)',
    'credential_no_password': 'اسم مستخدم بلا كلمة مرور',
    'session_token': 'جلسة أو مفتاح وصول',
    'raw_file_block': 'كتلة من أرشيف سارق بيانات',
    'vulnerability_reference': 'إشارة إلى ثغرة (CVE)',
    'ransomware_claim': 'ادعاء جهة ابتزاز',
    'personal_data': 'بيانات شخصية',
    'internal_file': 'ملف داخلي',
    'asset_mention': 'ذكر اسم أصل فقط',
    'unknown': 'غير محدد',
}
SEVERITY_AR = {
    'critical': 'حرجة', 'high': 'مرتفعة', 'medium': 'متوسطة',
    'low': 'منخفضة', 'none': 'لا شيء', 'unknown': 'غير محددة',
}
APPLICABILITY_AR = {
    'confirmed': 'مؤكد — معرّف أصل مطابق تمامًا',
    'probable': 'محتمل — يحتاج تأكيدًا',
    'mentioned': 'ذكر اسم فقط — ليس دليلًا على تعرّض',
    'none': 'لا يخصّ أصولنا',
    'unknown': 'تعذّر التقييم',
}
PRIORITY_AR = {
    'urgent': 'عاجلة', 'high': 'مرتفعة', 'normal': 'عادية',
    'track': 'متابعة', 'needs_verification': 'تحتاج تحققًا',
}


def _assessment_block(line, event):
    """Print the four judgements, or say plainly that none were made.

    This replaces the single 'درجة الفرز الأولي' line, which printed one
    blended number that answered three different questions at once and
    therefore answered none of them. A reader of this report has to be able to
    tell 'حرجة فنيًا لكننا لا نعرف إن كانت تخصّنا' from 'منخفضة لكنها أصلنا
    قطعًا' - two situations any single score renders identical.

    An old finding processed before the assessment existed has no block. It is
    labelled as not assessed, NOT as low: silence is not a clean bill.
    """
    a = event.get('assessment') or {}
    line('')
    line('التقييم:', 13)
    if not a:
        line('لم يُقيَّم — اكتشاف سابق لإضافة محرّك التقييم. غياب التقييم ليس حكمًا بانخفاض الخطورة.')
        return
    severity = a.get('technical_severity', 'unknown')
    applicability = a.get('asset_applicability', 'unknown')
    line(f"نوع المعلومة: {INFORMATION_TYPES_AR.get(a.get('information_type'), a.get('information_type', 'غير محدد'))}")
    line(f"الخطورة الفنية: {SEVERITY_AR.get(severity, severity)}")
    line(f"الانطباق على أصولنا: {APPLICABILITY_AR.get(applicability, applicability)}")
    line(f"أولوية المعالجة: {PRIORITY_AR.get(a.get('handling_priority'), a.get('handling_priority', 'تحتاج تحققًا'))}")
    facts = a.get('facts') or {}
    if facts.get('cvss_score') is not None:
        line('درجة CVSS:')
        line(str(facts['cvss_score']), direction='ltr')
    if facts.get('kev_listed'):
        line('مدرجة في CISA KEV — استغلال معروف في البرّية.')
    if a.get('policy_version'):
        line(f"نسخة سياسة التقييم: {a['policy_version']}")
    reasons = a.get('reasons') or []
    if reasons:
        line('سبب هذا الحكم:', 11)
        for reason in reasons:
            line(f'- {reason}', 9)
    if severity == 'unknown' or applicability == 'unknown':
        line('قيمة «غير محددة» تعني أننا لم نستطع إثباتها، لا أنها منخفضة.', 9)


def make_pdf(title, start, end, entries):
    class ReportPDF(FPDF):
        def footer(self):
            self.set_y(-12)
            self.set_font('Arabic', size=8)
            self.set_text_shaping(True, direction='ltr')
            self.cell(0, 6, str(self.page_no()), align='C')
    pdf = ReportPDF()
    pdf.set_auto_page_break(True, margin=16)
    pdf.set_margins(16, 16, 16)
    pdf.add_font('Arabic', fname=os.environ.get('REPORT_FONT', '/app/fonts/tahoma.ttf'))
    pdf.set_font('Arabic', size=11)
    pdf.set_text_shaping(True)
    pdf.set_title(title)
    pdf.set_author('OSINT Threat Platform')
    statuses = {'pending': 'بانتظار المراجعة', 'confirmed': 'تم التأكد', 'rejected': 'غير صحيح',
                'working': 'قيد المعالجة', 'resolved': 'تمت المعالجة'}

    def line(text, size=11, direction=None):
        pdf.set_font('Arabic', size=size)
        pdf.set_text_shaping(True, direction=direction)
        # CHAR wrapping keeps long URLs, hashes and secrets within the page.
        wrap = 'CHAR' if any(len(word) > 85 for word in str(text).split()) else 'WORD'
        pdf.multi_cell(0, 7, text=str(text), align='R', wrapmode=wrap, new_x='LMARGIN', new_y='NEXT')

    pdf.add_page()
    line('تقرير متابعة التسريبات', 20)
    line(title, 16)
    line('الفترة، بتوقيت دمشق:')
    line(f'{start} / {end}', direction='ltr')
    line('تاريخ إنشاء التقرير:')
    line(datetime.now(ZoneInfo('Asia/Damascus')).strftime('%Y-%m-%d %H:%M'), direction='ltr')
    line(f'عدد الاكتشافات: {len(entries)} | أدلة متاحة: {sum(bool(e["evidence"]) for e in entries)}')
    line('سري — يحتوي على محتوى التسريبات المتاح كاملاً، وقد يتضمن كلمات مرور وبيانات شخصية.')
    line('هذا التقرير يجمع الاكتشافات التي وصلت أو أصبحت أدلتها متاحة خلال الفترة. وجود بيانات مسربة لا يثبت صلاحية الدخول أو سبب التسريب.')
    line('الفحص البشري مطلوب. الاكتشافات المتعددة ليست بالضرورة حوادث مستقلة.')

    # Summary before detail: a reader has to see how much needs action before
    # paging through the findings. Ordered by what to do, not by a score -
    # 'عاجلة' is an instruction, '72' is not.
    counts, unassessed = {}, 0
    for e in entries:
        a = (e['event'].get('assessment') or {})
        if not a:
            unassessed += 1
            continue
        key = a.get('handling_priority', 'needs_verification')
        counts[key] = counts.get(key, 0) + 1
    if counts or unassessed:
        line('')
        line('ملخص حسب أولوية المعالجة:', 14)
        for key in ('urgent', 'high', 'normal', 'track', 'needs_verification'):
            if counts.get(key):
                line(f'{PRIORITY_AR[key]}: {counts[key]}')
        if unassessed:
            line(f'لم تُقيَّم: {unassessed}')
        if counts.get('needs_verification'):
            line('«تحتاج تحققًا» ليست منخفضة الخطورة — هي ما لم نستطع الحكم عليه بعد.', 9)

    for n, entry in enumerate(entries, 1):
        event = entry['event']
        pdf.add_page()
        line(f'الاكتشاف {n}: {event.get("title", "")}', 15)
        for label, value in (
            ('المصدر', event.get('source', '')),
            ('الأصول المطابقة', ', '.join(event.get('meta', {}).get('classification', {}).get('matched_values', []))),
            ('تاريخ الرصد لدى المصدر', event.get('observed_at', 'غير متوفر')),
            ('تاريخ الوصول للمنصة', event.get('ingested_at', 'غير متوفر')),
            ('حالة التحقق', statuses.get(entry.get('review', {}).get('validation', 'pending'))),
            ('حالة المعالجة', statuses.get(entry.get('review', {}).get('remediation', 'pending'))),
            ('ملاحظات الفريق', entry.get('review', {}).get('notes', '')),
            ('معرف الاكتشاف', event.get('id', '')),
            ('مرجع المصدر', event.get('meta', {}).get('leakradar_id') or event.get('url', '')),
        ):
            if label.startswith('تاريخ') and value and value != 'غير متوفر':
                line(label + ':')
                line(value, direction='ltr')
            else:
                line(f'{label}: {value}')
        _assessment_block(line, event)
        line(event.get('description', ''))
        if not entry['evidence']:
            line('محتوى الدليل غير متوفر في المخزن المحمي. قد يكون السجل مقفلاً أو فُك قبل إضافة حفظ الأدلة. لا يعني ذلك عدم وجود تسريب.')
        for ev in entry['evidence']:
            line('محتوى التسريب - تاريخ إتاحة الدليل:', 13)
            line(ev['available_at'], direction='ltr')
            line('SHA-256: ' + ev['sha256'], 8)
            payload = ev['payload']
            record = payload.get('record', payload)
            content = record.get('_text') if isinstance(record, dict) else None
            line(content or json.dumps(record, ensure_ascii=False, indent=2))
    return bytes(pdf.output())
