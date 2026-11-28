import Foundation

enum GitLabFixtures {
    static let mergedWithPipeline = """
    {"id": 577132660, "iid": 24, "project_id": 88780247, "title": "docs: add the readme images", "state": "merged",
     "draft": false, "created_at": "2026-11-28T07:14:12.781Z", "updated_at": "2026-11-28T07:14:18.711Z",
     "merged_at": "2026-11-28T07:14:18.861Z", "closed_at": null, "target_branch": "main",
     "source_branch": "docs/readme-images", "source_project_id": 88780247, "target_project_id": 88780247,
     "author": {"id": 1001, "username": "owner", "name": "Owner Name", "state": "active", "created_at": null,
                "avatar_url": "https://gitlab.com/uploads/-/system/user/avatar/1/avatar.png",
                "web_url": "https://gitlab.com/owner"},
     "sha": "ec0877b9cfc74cb2f77b8ddadf4326198bcfda7e", "detailed_merge_status": "not_open", "has_conflicts": false,
     "merge_when_pipeline_succeeds": false, "web_url": "https://gitlab.com/group/sub/app/-/merge_requests/24",
     "head_pipeline": {"id": 3126058856, "iid": 66, "project_id": 88780247, "status": "failed",
                       "source": "merge_request_event", "ref": "refs/merge-requests/24/head", "name": "",
                       "sha": "ec0877b9cfc74cb2f77b8ddadf4326198bcfda7e", "tag": false, "yaml_errors": "",
                       "updated_at": "2026-11-28T07:14:14.715Z", "created_at": "2026-11-28T07:14:14.358Z",
                       "started_at": null, "finished_at": "2026-11-28T07:14:14.712Z", "duration": 0,
                       "web_url": "https://gitlab.com/group/sub/app/-/pipelines/3126058856",
                       "detailed_status": {"icon": "status_failed", "text": "Failed", "group": "failed"}},
     "user": {"can_merge": true}, "work_in_progress": false}
    """

    static func mergeRequest(
        iid: Int = 750,
        state: String = "opened",
        draft: Bool = true,
        status: String = "unchecked",
        conflicts: Bool = false,
        source: Int = 88780219,
        target: Int = 88780219,
        pipeline: String = "null",
        updatedAt: String = "2026-11-28T03:45:10.982Z"
    ) -> String {
        """
        {"id": 577020145, "iid": \(iid), "project_id": 88780219, "title": "design: rate card", "state": "\(state)",
         "draft": \(draft), "created_at": "2026-11-28T03:40:03.498Z", "updated_at": "\(updatedAt)",
         "merged_at": null, "closed_at": null, "target_branch": "main", "source_branch": "design/rate-card",
         "source_project_id": \(source), "target_project_id": \(target),
         "author": {"id": 1001, "username": "owner", "name": "Owner Name", "state": "active"},
         "sha": "68e45da21448058877dadf8b288a0be9c13271e0", "detailed_merge_status": "\(status)",
         "has_conflicts": \(conflicts), "merge_when_pipeline_succeeds": false,
         "web_url": "https://gitlab.com/group/sub/app/-/merge_requests/\(iid)", "head_pipeline": \(pipeline),
         "user": {"can_merge": true}}
        """
    }

    static let ranJob = """
    {"id": 18316032272, "status": "failed", "stage": "build", "name": "workload", "ref": "refs/workloads/724ef11b00d",
     "tag": false, "coverage": null, "allow_failure": false, "created_at": "2026-11-24T10:36:15.444Z",
     "started_at": "2026-11-24T10:36:16.049Z", "finished_at": "2026-11-24T10:37:11.312Z", "erased_at": null,
     "duration": 55.263069, "queued_duration": 0.222416,
     "pipeline": {"id": 3107959234, "iid": 352, "project_id": 88780219, "status": "failed", "source": "duo_workflow",
                  "web_url": "https://gitlab.com/group/sub/app/-/pipelines/3107959234"},
     "failure_reason": "script_failure", "web_url": "https://gitlab.com/group/sub/app/-/jobs/18316032272",
     "artifacts": [{"file_type": "trace", "size": 77708, "filename": "job.log", "file_format": null}],
     "archived": false, "tag_list": ["gitlab--duo"]}
    """

    static let quotaJob = """
    {"id": 18448102491, "status": "failed", "stage": "test", "name": "check", "ref": "refs/merge-requests/24/head",
     "tag": false, "coverage": null, "allow_failure": false, "created_at": "2026-11-28T07:14:14.390Z",
     "started_at": null, "finished_at": "2026-11-28T07:14:14.529Z", "erased_at": null, "duration": null,
     "queued_duration": null, "failure_reason": "ci_quota_exceeded",
     "web_url": "https://gitlab.com/group/sub/app/-/jobs/18448102491", "artifacts": [], "runner": null,
     "archived": false, "tag_list": []}
    """

    static func job(_ name: String, _ status: String, stage: String = "test", allowFailure: Bool = false, id: Int = 1) -> String {
        """
        {"id": \(id), "status": "\(status)", "stage": "\(stage)", "name": "\(name)", "allow_failure": \(allowFailure),
         "started_at": null, "finished_at": null, "web_url": "https://gitlab.com/group/sub/app/-/jobs/\(id)"}
        """
    }

    static let signedIn = """
    {"hosts": [{"host": "gitlab.com", "state": "success", "user": "owner", "token_source": "keyring",
                "git_protocol": "https", "api_protocol": "https", "api_endpoint": "https://gitlab.com/api/v4/",
                "graphql_endpoint": "https://gitlab.com/api/graphql/"}]}
    """

    static let signedOut = """
    {"hosts": [{"host": "gitlab.com", "state": "error",
                "error": "GET https://gitlab.com/api/v4/user: 401 {message: 401 Unauthorized}",
                "token_source": "keyring", "git_protocol": "ssh", "api_protocol": "https",
                "api_endpoint": "https://gitlab.com/api/v4/", "graphql_endpoint": "https://gitlab.com/api/graphql/"}]}
    """

    static let trace = """
    2026-11-24T10:36:16.376525Z 00O \u{1B}[0KRunning with gitlab-runner 19.7.0~pre.2722.gd797ffaa (d797ffaa)\u{1B}[0;m
    2026-11-24T10:36:16.376627Z 00O \u{1B}[0K\u{1B}[36;1mResolving secrets\u{1B}[0;m\u{1B}[0;m
    2026-11-24T10:37:10.665573Z 00O+section_start:1795516630:cleanup_file_variables\r\u{1B}[0K
    2026-11-24T10:37:10.665588Z 00O+\u{1B}[0K\u{1B}[36;1mCleaning up project directory and file based variables\u{1B}[0;m\u{1B}[0;m
    2026-11-24T10:37:11.012027Z 00O section_end:1795516631:cleanup_file_variables\r\u{1B}[0K
    2026-11-24T10:37:11.106299Z 00O \u{1B}[31;1mERROR: Job failed: exit code 1\u{1B}[0;m
    """

    static let configuration = """
    git_protocol: ssh
    host: gitlab.com
    hosts:
        gitlab.com:
            api_protocol: https
            api_host: gitlab.com
            user: owner
        code.example.org:
            api_protocol: https
            user: owner
    no_prompt: false
    """
}
