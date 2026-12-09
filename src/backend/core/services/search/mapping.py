"""OpenSearch index and mapping configuration."""

import os

from django.conf import settings

# When running under pytest-xdist, give every worker its own index so parallel
# test workers do not race on the same shared index (create/delete/index
# operations would otherwise step on each other and surface as flaky
# `resource_already_exists_exception` / missing-doc errors).
# In production PYTEST_XDIST_WORKER is unset.
_XDIST_WORKER = os.environ.get("PYTEST_XDIST_WORKER", "")


def get_message_index() -> str:
    """Return the name of the OpenSearch index that holds the messages.

    The name is ``<OPENSEARCH_INDEX_PREFIX>messages``. The prefix is used as it
    is, with no separator added: with the default (empty) prefix the name stays
    ``messages``. A prefix lets several instances share one OpenSearch cluster,
    each on its own index (and so, with the security plugin, on its own role
    pattern ``<prefix>*``). End the prefix with a separator, for example
    ``tenant-a_``, so that one prefix is never the start of another.
    """
    name = f"{settings.OPENSEARCH_INDEX_PREFIX}messages"
    return f"{name}_{_XDIST_WORKER}" if _XDIST_WORKER else name


# Schema definitions
MESSAGE_MAPPING = {
    "settings": {
        "number_of_shards": 1,
        "number_of_replicas": 0,
        # OpenSearch defaults to 1s — too aggressive under sustained
        # indexing load because every refresh rebuilds segment-level
        # caches (notably the join-field global ordinal). Test fixtures
        # call ``indices.refresh()`` explicitly so this does not slow
        # them down. To change on an existing index, push a settings
        # update via ``PUT /<index>/_settings``.
        "refresh_interval": "5s",
        "analysis": {
            "analyzer": {
                "email_analyzer": {
                    "type": "custom",
                    "tokenizer": "standard",
                    "filter": ["lowercase", "asciifolding", "email_ngram"],
                }
            },
            "filter": {
                "email_ngram": {"type": "edge_ngram", "min_gram": 2, "max_gram": 20}
            },
        },
    },
    "mappings": {
        "_source": {
            "includes": [
                "thread_id",
            ]
        },
        "properties": {
            # Join to allow parent-child relationship between Thread and Message
            "relation": {"type": "join", "relations": {"thread": "message"}},
            # Thread fields
            "thread_id": {"type": "keyword"},
            "mailbox_ids": {"type": "keyword"},
            "unread_mailboxes": {"type": "keyword"},
            "starred_mailboxes": {"type": "keyword"},
            # Message fields
            "message_id": {"type": "keyword"},
            "mime_id": {"type": "keyword"},
            "created_at": {"type": "date"},
            "sent_at": {"type": "date"},
            # Subject with text analysis for searching
            "subject": {
                "type": "text",
                "fields": {"keyword": {"type": "keyword", "ignore_above": 256}},
            },
            # Contacts
            "sender_name": {
                "type": "text",
                "analyzer": "email_analyzer",
                "search_analyzer": "standard",
            },
            "sender_email": {
                "type": "keyword",
                "fields": {
                    "text": {
                        "type": "text",
                        "analyzer": "email_analyzer",
                        "search_analyzer": "standard",
                    }
                },
            },
            "to_name": {
                "type": "text",
                "analyzer": "email_analyzer",
                "search_analyzer": "standard",
            },
            "to_email": {
                "type": "keyword",
                "fields": {
                    "text": {
                        "type": "text",
                        "analyzer": "email_analyzer",
                        "search_analyzer": "standard",
                    }
                },
            },
            "cc_name": {
                "type": "text",
                "analyzer": "email_analyzer",
                "search_analyzer": "standard",
            },
            "cc_email": {
                "type": "keyword",
                "fields": {
                    "text": {
                        "type": "text",
                        "analyzer": "email_analyzer",
                        "search_analyzer": "standard",
                    }
                },
            },
            "bcc_name": {
                "type": "text",
                "analyzer": "email_analyzer",
                "search_analyzer": "standard",
            },
            "bcc_email": {
                "type": "keyword",
                "fields": {
                    "text": {
                        "type": "text",
                        "analyzer": "email_analyzer",
                        "search_analyzer": "standard",
                    }
                },
            },
            # Content fields
            "text_body": {"type": "text"},
            "html_body": {"type": "text"},
            # Flags
            "is_draft": {"type": "boolean"},
            "is_trashed": {"type": "boolean"},
            "is_archived": {"type": "boolean"},
            "is_spam": {"type": "boolean"},
            "is_sender": {"type": "boolean"},
        },
    },
}
