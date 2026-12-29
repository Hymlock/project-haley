#!/usr/bin/env python3
"""Convert Open English WordNet (WN-LMF XML, CC BY 4.0, https://en-word.net) into
Haley's offline dictionary file (lib/services/haley_dictionary.dart).

Usage: python tool/build_dictionary.py english-wordnet-2025.xml.gz oewn.tsv

Output: one line per lower-case word, sorted by its UTF-8 bytes:
    word TAB [{"p": pos, "d": definition, "s": [synonyms], "a": [opposites], "e": example}, ...]
Copy the result to Android/data/<package>/files/models/dictionary/oewn.tsv.
Standard library only; streams the XML so it runs in little memory.
"""
import gzip
import json
import sys
import xml.etree.ElementTree as ET


def _open(path):
    return gzip.open(path, 'rb') if path.endswith('.gz') else open(path, 'rb')


def convert(src, dst):
    entries = []          # (lemma, pos, [sense ids], [synset ids])
    sense_synset = {}     # sense id -> synset id
    sense_lemma = {}      # sense id -> lemma
    sense_antonyms = {}   # sense id -> [target sense ids]
    synsets = {}          # synset id -> (definition, example)
    members = {}          # synset id -> [lemmas]

    lemma = pos = None
    senses = []
    for event, el in ET.iterparse(_open(src), events=('start', 'end')):
        tag = el.tag.rsplit('}', 1)[-1]
        if event == 'start':
            if tag == 'LexicalEntry':
                lemma, pos, senses = None, None, []
            continue
        if tag == 'Lemma':
            lemma = el.get('writtenForm')
            pos = el.get('partOfSpeech')
        elif tag == 'Sense':
            sid, syn = el.get('id'), el.get('synset')
            senses.append(sid)
            sense_synset[sid] = syn
            sense_lemma[sid] = lemma
            members.setdefault(syn, []).append(lemma)
            for rel in el:
                if rel.tag.rsplit('}', 1)[-1] == 'SenseRelation' and rel.get('relType') == 'antonym':
                    sense_antonyms.setdefault(sid, []).append(rel.get('target'))
        elif tag == 'LexicalEntry':
            if lemma:
                entries.append((lemma, pos, senses))
            el.clear()
        elif tag == 'Synset':
            definition = example = ''
            for child in el:
                ct = child.tag.rsplit('}', 1)[-1]
                if ct == 'Definition' and not definition:
                    definition = (child.text or '').strip()
                elif ct == 'Example' and not example:
                    example = (child.text or '').strip().strip('"')
            synsets[el.get('id')] = (definition, example)
            el.clear()

    words = {}
    for lemma, pos, sense_ids in entries:
        key = lemma.lower()
        out = words.setdefault(key, [])
        for sid in sense_ids:
            syn = sense_synset[sid]
            definition, example = synsets.get(syn, ('', ''))
            if not definition:
                continue
            item = {'p': pos, 'd': definition}
            others = [m for m in members.get(syn, []) if m.lower() != key]
            if others:
                item['s'] = others
            opp = [sense_lemma[t] for t in sense_antonyms.get(sid, []) if t in sense_lemma]
            if opp:
                item['a'] = opp
            if example:
                item['e'] = example
            out.append(item)

    lines = [(k.encode('utf-8'), json.dumps(v, ensure_ascii=False, separators=(',', ':')))
             for k, v in words.items() if v and '\t' not in k and '\n' not in k]
    lines.sort(key=lambda kv: kv[0])
    with open(dst, 'wb') as f:
        for k, v in lines:
            f.write(k + b'\t' + v.encode('utf-8') + b'\n')
    return len(lines)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    print(f'{convert(sys.argv[1], sys.argv[2])} words written to {sys.argv[2]}')
