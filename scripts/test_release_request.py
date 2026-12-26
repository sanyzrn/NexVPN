import unittest
from unittest.mock import Mock

from release_request import release_channel


class ReleaseRequestTests(unittest.TestCase):
    def setUp(self):
        repo = {"full_name": "owner/NexVPN"}
        self.env = dict(GITHUB_REPOSITORY=repo["full_name"], GITHUB_SHA="tested",
                        GITHUB_REF="refs/heads/main", GITHUB_EVENT_NAME="workflow_run")
        self.run = dict(path=".github/workflows/build.yml", event="push", conclusion="success",
                        head_branch="main", head_sha="tested", head_repository=repo)
        self.pr = dict(number=4, merged_at="2026-12-26", merge_commit_sha="tested",
                       base=dict(ref="main", repo=repo), head=dict(repo=repo),
                       labels=[dict(name="release-beta")])
        self.lookup = Mock(return_value=[self.pr])

    def channel(self):
        return release_channel(self.env, dict(action="completed", workflow_run=self.run), self.lookup)

    def test_selects_label_on_exact_tested_merge(self):
        self.assertEqual(self.channel(), "beta")
        self.lookup.assert_called_once_with("owner/NexVPN", "tested")
        self.pr["labels"] = [dict(name="release"), dict(name="bug")]
        self.assertEqual(self.channel(), "stable")

    def test_no_request_or_ambiguous_request(self):
        self.pr["labels"] = []
        self.assertIsNone(self.channel())
        self.pr["labels"] = [dict(name="release"), dict(name="release-beta")]
        with self.assertRaises(ValueError):
            self.channel()
        self.lookup.return_value = []
        self.assertIsNone(self.channel())

    def test_untrusted_or_stale_run_cannot_reach_pr_lookup(self):
        for key, value in (("conclusion", "failure"), ("event", "pull_request"),
                           ("head_branch", "feature"), ("head_sha", "older"),
                           ("head_repository", dict(full_name="fork/NexVPN")),
                           ("path", ".github/workflows/other.yml")):
            with self.subTest(key=key):
                original = self.run[key]
                self.run[key] = value
                self.assertIsNone(self.channel())
                self.run[key] = original
        self.env["GITHUB_REF"] = "refs/pull/4/merge"
        self.assertIsNone(self.channel())
        self.lookup.assert_not_called()

    def test_stale_fork_or_unmerged_associations_are_ignored(self):
        for patch in (dict(merge_commit_sha="older"), dict(merged_at=None),
                      dict(head=dict(repo=None)), dict(head=dict(repo=dict(full_name="fork/NexVPN"))),
                      dict(base=dict(ref="beta"))):
            with self.subTest(patch=patch):
                self.lookup.return_value = [dict(self.pr, **patch)]
                self.assertIsNone(self.channel())

    def test_manual_channel_is_independent_of_pr_labels(self):
        self.env.update(GITHUB_EVENT_NAME="workflow_dispatch", MANUAL_BETA="true")
        self.assertEqual(self.channel(), "beta")
        self.env["MANUAL_BETA"] = "false"
        self.assertEqual(self.channel(), "stable")
        self.lookup.assert_not_called()
