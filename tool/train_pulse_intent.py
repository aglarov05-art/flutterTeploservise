"""Rebuild Pulse's on-device topic suggestion from synthetic Russian phrases.

Run python3 tool/train_pulse_intent.py with NumPy 2 installed. No network,
production data, language model or training library is needed by Flutter.
Check the exported weights with flutter test test/pulse_intent_test.dart.
"""

import base64
from pathlib import Path
import re
import textwrap

import numpy as np


OUTPUT = Path(__file__).resolve().parents[1] / 'lib/services/pulse_intent_weights.dart'
WIDTH = 24
PREFIX = 6
# Distinguish показания / показатели, проблемы / проблемные,
# пропуски / пропустили, платежи / платежки and поступления / поступили.
LONG_PREFIXES = {'показа': 7, 'пробле': 8, 'пропус': 7, 'поступ': 7, 'платеж': 7}
# The default six-character prefix can include an inflection on short stems.
# Keep meaningful distinctions (долг / долгосрочный, работ / работает).
SHORT_STEMS = ('льгот', 'риск', 'жалоб', 'оплат', 'сводк', 'котл', 'услуг', 'отмен')

# Short author-written examples, separated by |. The last label is an
# abstention target for phrases with no specific subject.
EXAMPLES = {
    'executive': (
        'главные показатели|сводка|общий отчет|общая сводка|'
        'сводка по организации|приоритеты организации|'
        'сводная картина|итоги организации|финансы и инциденты|'
        'обзор|обзор компании|итоги компании|итоги работы организации|'
        'сводный обзор|риски предприятия|риски организации|обзор показателей|'
        'общие итоги|итоги работы|общие показатели организации|'
        'обращения долг инциденты'
    ),
    'collection': (
        'собираемость|платежи|платеж|платежам|платежей|поступления|оплата|оплаты|оплачено|'
        'собрали платежей|оплата начислений|заплатили|поступило оплат|'
        'доля оплаченных начислений|динамика платежей|сбор платежей|'
        'поступления по начислениям|отношение платежей к начислениям|'
        'поступления за услуги|доля оплат|оплата по квитанциям|'
        'платежи в счет начислений|поступления задолженность|'
        'оплаты за услуги|собираемость начислений'
    ),
    'charges': (
        'начисления|сальдо|задвоение|квитанции|платежка|ошибки начисления|'
        'расхождения сальдо|расхождения в квитанциях|дубли услуг|'
        'дублирование начислений|ошибки в платежке|проверка начислений|'
        'выпуск квитанций|задвоенные услуги|двойные начисления|'
        'повторные начисления|двойная оплата в квитанциях|начислили дважды|'
        'дважды начислили услугу|повторное начисление услуги'
    ),
    'appeals': (
        'обращения|жалобы|жалоб|заявки|заявления жильцов|обращения жителей|'
        'просроченные обращения|ответы|ответа|ответили|обращения гис жкх|просроченные ответы|'
        'жалуется на отопление|жалобам|жалобу|жалуются жители|темы жалоб|'
        'темы обращений|открытые обращения|обращения без ответа|сроки ответа|'
        'жалобы на отопление|жалобы на начисления|сводка по обращениям|'
        'обращаются жители|сроки ответов|поступили жалобы жителей|'
        'заявок|заявок по отоплению|обращения по отоплению|заявки по отоплению|'
        'заявка|заявкам|количество жалоб|темы заявок|открытые заявки|'
        'сроки по заявкам|отвечено на обращения'
    ),
    'meters': (
        'приборы|счетчики|показания|аномалии|отклонения показаний|'
        'поверка|приборы учета|пропуски показаний|ипу|одпу|скачки расхода|'
        'скачок расхода|счетчики тепла|расход по счетчикам|отклонения расхода|'
        'аномалии потребления|просрочены поверки|аномальные показания|'
        'необычный расход|проверка показаний|проверка счетчиков|'
        'всплеск показаний|отклонение потребления'
    ),
    'recovery': (
        'должники|долги|долг|долга|задолженность|взыскание|обещания|'
        'уведомления|погашение|старый долг|долгами|долгов|дебиторка|'
        'должны|долгах|долге|долгу|долгом|погашение задолженности|обещания оплаты|'
        'работа с должниками|просроченные долги|обещали оплатить|'
        'долга погашено|уведомления должникам|обещания и погашение|'
        'претензии должникам|погасили долги|выполненные обещания оплаты|'
        'обещал заплатить|сроки взыскания'
    ),
    'audit': (
        'аудит|журнал|журнал действий|операции|перерасчеты|исправления|'
        'аудит финансов|массовые операции|журнал операций|история операций|'
        'действия сотрудников|исправление начислений|финансовые операции|'
        'отмена платежей|отмена операций|журнал кассира|история изменений|'
        'корректировка начислений|кто исправил квитанцию|перерасчет начислений|'
        'массовые корректировки|действия бухгалтера'
    ),
    'benefits': (
        'льготы|льгот|льготники|субсидии|компенсации|получатели субсидий|'
        'начисленные льготы|льготы по категориям|льгота на отопление|льготы жильцам|'
        'субсидии на оплату|компенсации за отопление|компенсации жильцам|'
        'льготы по услугам'
    ),
    'works': (
        'план работ|выполненные работы|работы по дому|ремонт домов|'
        'выполнение плана|выполнение работ|содержание домов|план и факт|объем работ|'
        'стоимость работ|невыполненные работы|плановые работы|работы ук|'
        'затраты на работы|затраты на содержание|затраты на ремонт|'
        'план ремонта|ремонт подъездов|содержание жилья|сроки выполнения работ'
    ),
    'houses': (
        'рейтинг|проблемные дома|худшие дома|риск по домам|отстающие дома|'
        'неблагополучные дома|проблемные адреса|рейтинг по долгам и обращениям|'
        'дома с жалобами и долгами|жалоб и долгов|дома группы риска'
    ),
    'efficiency': (
        'котельная|котла|котлов|котлы|кпд|эффективность|выработка|газ|газа|'
        'расход газа|ресурсы котельных|затраты на гкал|электроэнергия котельной|'
        'выработано тепла|потери котельных|работу котельных|работа котельных|'
        'расход котельной|перерасход газа|производство тепла|экономичность котлов|'
        'топливо|расход топлива|топливная эффективность|затраты топлива на гкал|'
        'стоимость выработки тепла|затраты на выработку'
    ),
    'maintenance': (
        'обслуживание|техобслуживание|ремонт котлов|наработка|моточасы|'
        'техническое обслуживание|план обслуживания|просрочено ТО|'
        'просроченное ТО котлов|просрочено ТО котельной|поверка оборудования|'
        'обслуживание котельных|ТО котельной|ремонт котельной|поверки котельной|'
        'сроки обслуживания оборудования|ТО|сроки обслуживания|'
        'обслуживание котлов|плановое обслуживание котлов|поверки котлов|'
        'наработка котлов|наработка котельных|наработка оборудования|'
        'моточасы котельной|техобслуживание котельных|план ТО'
    ),
    'debt_forecast': (
        'прогноз долгов|спрогнозируй долги|спрогнозируй задолженность|'
        'прогноз задолженности|прогноз долга|прогноз долг|'
        'будет долг|будет долг в следующем месяце|будут долги|долг вырастет|'
        'долги в будущем|ожидаемый долг|ожидаемая задолженность|'
        'следующий месяц долг|будет задолженность|долга будет|останется долга|'
        'прогноз задолженности по платежам|задолженность через месяц|'
        'прогноз дебиторки|рост долга|прогноз долга на следующий месяц'
    ),
    'heat_forecast': (
        'прогноз тепла|прогноз отопления|прогноз гкал|спрогнозируй тепло|'
        'потребление тепла|расход тепла|теплопотребление|'
        'будет расход тепла|потребность в тепле|потребляем тепло|'
        'тепла понадобится|потребим гкал|тепловая энергия|'
        'прогноз расхода тепла|прогноз по одпу|прогноз тепла по счетчикам|'
        'прогноз тепла по показаниям счетчиков|прогноз потребления по счетчикам|'
        'гкал через месяц|следующий месяц отопление|прогноз потребления тепла'
    ),
    '': (
        'прогноз|спрогнозируй|будет|следующий месяц|отчет о работе|'
        'будут|общие вопросы|организация|работа|просроченные|'
        'расход|потребление|план|динамика|прогноз погоды|работает сотрудников|сотрудники|'
        'показатели|история|итоги|проблемы|темы|плановые|адреса|услуги|'
        'прогноз тепла и долга|'
        'долги и потребление тепла|работу|обращения и расход газа|'
        'обращения и аномалии в показаниях|прогноз задолженности и тепла|'
        'спрогнозируй долг и потребление тепла|прогноз долгов и расхода тепла'
    ),
}


def features(text):
    words = re.findall('[а-яa-z]+', text.lower().replace('ё', 'е'))
    tokens = set()
    for word in words:
        if len(word) < 3 or word in {'без', 'дому', 'дома', 'домов', 'домам', 'сколько',
                                    'месяц', 'месяце', 'отчет', 'кто', 'количество', 'сроки',
                                    'проверка', 'жильцов', 'жильцам', 'жители', 'жителей'}:
            continue
        length = LONG_PREFIXES.get(word[:PREFIX], PREFIX)
        tokens.add(next((stem for stem in SHORT_STEMS if word.startswith(stem)), word[:length]))
    if re.search(r'(^|[^А-Яа-яЁёA-Za-z])ТО($|[^А-Яа-яЁёA-Za-z])', text):
        tokens.add('ТО')
    return tokens


def training_set():
    cases = [
        (features(phrase), label)
        for label, phrases in enumerate(EXAMPLES.values())
        for phrase in phrases.split('|')
    ]
    # Vary actions and measurements independently of their objects. E.g.
    # plant equipment occurs in both efficiency and maintenance reports.
    plant = ('оборудования', 'котлов', 'котельной')
    for label, (properties, objects) in {
        'efficiency': (('кпд', 'затраты топлива', 'экономичность', 'расход газа'), plant),
        'maintenance': (('обслуживание', 'техническое обслуживание', 'поверка',
                         'график ТО', 'моточасы', 'наработка'), plant),
        'meters': (('скачки', 'скачок', 'отклонения', 'аномалии'), ('показаний', 'расхода', 'потребления')),
        'audit': (('исправления', 'отмена', 'корректировка', 'массовые изменения'),
                  ('платежей', 'начислений', 'операций')),
        'charges': (('задвоение', 'дублирование', 'ошибки', 'повторный расчет'),
                    ('услуг', 'начислений', 'квитанций')),
    }.items():
        for item in objects:
            for prop in properties:
                cases.append((features(f'{prop} {item}'), list(EXAMPLES).index(label)))

    # Keep one bit per observed topic, before adding generic document prefixes
    # or mixed examples. A modifier alone must not suggest an unrelated topic.
    support = {}
    for words, label in cases:
        for word in words:
            support[word] = support.get(word, 0) | (1 << label)

    # A summary is often just a document format. Preserve the subject.
    augmented = []
    for tokens, label in cases:
        if label not in (0, len(EXAMPLES) - 1) and len(tokens) == 1:
            for prefix in ('сводка', 'обзор'):
                augmented.append((tokens | features(prefix), label))
    # Keep twice the weight on the original labels without a document prefix.
    cases = cases * 2 + augmented
    # Voice commands and typed requests use both прогноз and спрогнозируй.
    variants = []
    for tokens, label in cases:
        for a, b in [('прогно', 'спрогн'), ('спрогн', 'прогно')]:
            if a in tokens:
                variants.append((tokens - {a} | {b}, label))
    cases.extend(variants)
    assert all(tokens for tokens, _ in cases) and list(EXAMPLES)[-1] == ''
    vocab = sorted(set.union(*(tokens for tokens, _ in cases)))
    x = np.zeros((len(cases), len(vocab)))
    y = np.eye(len(EXAMPLES))[[label for _, label in cases]]
    for row, (tokens, _) in enumerate(cases):
        for token in tokens:
            x[row, vocab.index(token)] = 1

    # Mixtures of unrelated topics should have split probability, not a
    # confident winner. Clear single-topic examples carry most of the weight.
    rng = np.random.default_rng(42)
    positives = np.where(y[:, -1] == 0)[0]
    a, b = rng.choice(positives, size=(2, 1600))
    single = np.where((y[:, -1] == 0) & (x.sum(axis=1) == 1))[0]
    single = single[np.unique(x[single], axis=0, return_index=True)[1]]
    a = np.r_[a, np.repeat(single, len(single))]
    b = np.r_[b, np.tile(single, len(single))]
    mixed_x = np.maximum(x[a], x[b])
    mixed_y = (y[a] + y[b]) * 0.5
    # Do not train the model to abstain on a combination already labelled
    # as a single request, e.g. «поверка» + «оборудование».
    known = {row.tobytes() for row in np.packbits(x.astype(bool), axis=1)}
    novel = [row.tobytes() not in known for row in np.packbits(mixed_x.astype(bool), axis=1)]
    mixed_x = mixed_x[novel]
    mixed_y = mixed_y[novel]
    x = np.vstack([np.tile(x, (8, 1)), mixed_x])
    y = np.vstack([np.tile(y, (8, 1)), mixed_y])
    x /= np.linalg.norm(x, axis=1, keepdims=True)
    masks = b''.join(support[word].to_bytes(2, 'big') for word in vocab)
    return vocab, masks, np.column_stack([np.ones(len(x)), x]), y


def train(x, y):
    """One ReLU layer and a softmax output, fitted with full-batch Adam."""
    rng = np.random.default_rng(17)
    w = rng.normal(0, 0.2, (x.shape[1], WIDTH))
    v = rng.normal(0, 0.2, (WIDTH, y.shape[1]))
    moments = [0, 0]
    variances = [0, 0]
    for step in range(1, 251):
        hidden = np.maximum(0, x @ w)
        logits = hidden @ v
        p = np.exp(logits - logits.max(axis=1, keepdims=True))
        error = (p / p.sum(axis=1, keepdims=True) - y) / len(x)
        grads = (x.T @ ((error @ v.T) * (hidden > 0)), hidden.T @ error)
        for i, (matrix, grad) in enumerate(zip((w, v), grads)):
            moments[i] = 0.9 * moments[i] + 0.1 * grad
            variances[i] = 0.999 * variances[i] + 0.001 * grad**2
            alpha = 0.035 * (1 - 0.999**step)**0.5 / (1 - 0.9**step)
            matrix -= alpha * moments[i] / (variances[i]**0.5 + 1e-8)
    return w, v


def dart_base64(data):
    payload = base64.b64encode(data).decode('ascii')
    return '\n'.join(f"    '{line}'" for line in textwrap.wrap(payload, 72))


def export():
    vocab, masks, x, y = training_set()
    w, v = train(x, y)
    # Symmetric int8 quantization. ReLU is homogeneous, so one product
    # of scales is sufficient after the second layer.
    scale = 1.0
    data = bytearray()
    for matrix in (w, v):
        if not np.isfinite(matrix).all():
            raise ValueError('Non-finite model weights')
        factor = np.max(np.abs(matrix)) / 127
        data.extend(np.rint(matrix / factor).astype('int8').tobytes())
        scale *= factor
    labels = ''.join(f"  '{key}',\n" for key in EXAMPLES)
    prefixes = ''.join(f"  '{key}': {size},\n" for key, size in LONG_PREFIXES.items())
    stems = ''.join(f"  '{stem}',\n" for stem in SHORT_STEMS)
    tokens = ''.join(f"  '{key}',\n" for key in vocab)
    OUTPUT.write_text(f"""// Generated by python3 tool/train_pulse_intent.py. Do not edit.
part of 'pulse_intent.dart';

const _prefix = {PREFIX};
const _longPrefixes = {{
{prefixes}}};
const _shortStems = [
{stems}];
const _width = {WIDTH};
const _scale = {float(scale):.10g};
const _kinds = [
{labels}];
const _vocabulary = [
{tokens}];
const _topicMasks =
{dart_base64(masks)};
const _packed =
{dart_base64(data)};
""", encoding='utf-8')
    print(f'{len(vocab)} features, {len(data)} bytes of weights, {len(masks)} bytes of masks')


if __name__ == '__main__':
    export()
