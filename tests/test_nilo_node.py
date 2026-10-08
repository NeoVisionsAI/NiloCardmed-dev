from nilocardmed.system.nilo_node import build_nilo_node_status, is_nilo_node_ssid


def test_is_nilo_node_ssid():
    assert is_nilo_node_ssid("Nilo-Node-Lab") is True
    assert is_nilo_node_ssid("Oficina") is False


def test_build_nilo_node_status_when_connected():
    from nilocardmed.config.models import NiloNodeSettings

    status = build_nilo_node_status(
        {"connected": True, "ssid": "My-Nilo-Node", "gateway": "10.0.0.1"},
        NiloNodeSettings(),
    )
    assert status["connected"] is True
    assert status["health_url"] == "http://10.0.0.1/health"
