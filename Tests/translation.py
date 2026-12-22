"""Batching and checking of paragraph translations, without a model or a PDF."""
import json
import unittest

from flow import translation_batches, translation_texts


def paragraphs(*sizes):
    return [{'id': 'p%02d' % n, 'text': 'x' * size} for n, size in enumerate(sizes)]


def unique(pairs):
    keys = [k for k, _ in pairs]
    if len(keys) != len(set(keys)):
        raise ValueError('duplicate key')
    return dict(pairs)


class Batches(unittest.TestCase):
    def sizes(self, *lengths):
        return [len(batch) for batch in translation_batches(paragraphs(*lengths))]

    def test_short_paragraphs_fill_eight_per_request(self):
        self.assertEqual(self.sizes(*[300] * 20), [8, 8, 4])

    def test_long_paragraphs_close_a_batch_after_five(self):
        self.assertEqual(self.sizes(*[2500] * 12), [5, 5, 2])

    def test_one_huge_paragraph_stays_alone(self):
        self.assertEqual(self.sizes(300, 20000, 300), [1, 1, 1])

    def test_order_is_kept_and_nothing_is_dropped(self):
        rows = paragraphs(*[900] * 23)
        self.assertEqual([r['id'] for b in translation_batches(rows) for r in b], [r['id'] for r in rows])


class Replies(unittest.TestCase):
    ids = ['a', 'b']

    def reply(self, items):
        return json.dumps({'translations': [{'id': k, 'text': t} for k, t in items]})

    def test_exact_ids_in_order_are_accepted(self):
        self.assertEqual(translation_texts(self.reply([('a', ' 一 '), ('b', '二')]), self.ids, unique), {'a': '一', 'b': '二'})

    def test_any_mismatch_is_rejected(self):
        for items in ([('a', '一')], [('b', '二'), ('a', '一')], [('a', '一'), ('b', '二'), ('c', '三')],
                      [('a', '一'), ('a', '一')], [('a', '一'), ('x', '二')], [('a', '一'), ('b', '  ')]):
            with self.subTest(items=items), self.assertRaises(ValueError):
                translation_texts(self.reply(items), self.ids, unique)

    def test_broken_replies_are_rejected(self):
        for raw in ('', '{"translations":', '[]', '{"translations":{}}', '{"translations":[1]}'):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                translation_texts(raw, self.ids, unique)


if __name__ == '__main__':
    unittest.main()
