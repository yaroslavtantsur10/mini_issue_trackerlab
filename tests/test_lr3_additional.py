def test_lr3_unassign_in_progress_preserves_fields(client):
    response = client.post(
        "/issues",
        json={
            "title": "Check save button",
            "description": "Button does not respond",
            "priority": "high",
        },
    )
    assert response.status_code == 201
    issue_id = response.json()["id"]
    path = f"/issues/{issue_id}"

    response = client.patch(path, json={"assignee_id": 1})
    assert response.status_code == 200

    response = client.patch(
        f"{path}/status",
        json={"status": "IN_PROGRESS"},
    )
    assert response.status_code == 200

    response = client.get(path)
    assert response.status_code == 200
    before = response.json()
    assert before["assignee_id"] == 1
    assert before["status"] == "IN_PROGRESS"

    response = client.patch(path, json={"assignee_id": None})
    assert response.status_code == 200

    expected = {**before, "assignee_id": None}
    assert response.json() == expected

    response = client.get(path)
    assert response.status_code == 200
    assert response.json() == expected
