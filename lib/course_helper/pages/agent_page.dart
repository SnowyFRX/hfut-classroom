import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../agent/agent_models.dart';
import '../../agent/classroom_agent.dart';
import '../../app_controller.dart';
import '../../ui/agent_workspace_page.dart';

/// 轻量转发到独立一级页面 [AgentWorkspacePage]，保持向后兼容。
class AgentPage extends StatelessWidget {
  final AppController app;
  final ClassroomAgent? localAgent;
  final Dio? relayDio;
  final Future<List<AgentAttachment>> Function()? pickAttachments;

  const AgentPage({
    super.key,
    required this.app,
    this.localAgent,
    this.relayDio,
    this.pickAttachments,
  });

  @override
  Widget build(BuildContext context) {
    return AgentWorkspacePage(
      app: app,
      localAgent: localAgent,
      relayDio: relayDio,
      pickAttachments: pickAttachments,
    );
  }
}
