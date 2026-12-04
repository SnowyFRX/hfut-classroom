import 'dart:async';
import 'dart:convert';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dio/dio.dart';

import 'agent_config.dart';
import 'cli_tools.dart';

/// 基于 dart_agent_core 封装的纯 Dart OpenAI 兼容 Tool Calling 运行时
class DartAgentRuntime {
  static const String defaultSystemPrompt =
      '你是合工大课堂工作台内置智能体（HFUT Classroom Agent）。'
      '你可以通过安全工具查询课表、课程活动、转写内容、作业与任务状态，并在授权范围内协助签到、题目草稿分析、课后总结与异常告警。'
      '严格遵守策略边界：当工具返回当前策略禁止自动提交时，不得越权重试提交，应转为草稿并向用户推送清晰提醒。'
      '所有回复简洁、准确、使用中文，不输出任何 Cookie、Token 或密码。';

  final Dio? dio;

  const DartAgentRuntime({this.dio});

  /// 执行多轮 Tool Calling 循环（非流式兼容入口），返回最终文本回复与工具调用轨迹
  Future<({String reply, List<AgentToolTrace> traces})> execute({
    required AgentConfig config,
    required String apiKey,
    required String prompt,
    required List<AgentToolDefinition> tools,
    List<AgentAttachment> attachments = const [],
    List<Map<String, dynamic>> history = const [],
    String? systemPrompt,
  }) async {
    var finalReply = '';
    final traces = <AgentToolTrace>[];
    String? streamError;

    await for (final event in executeStream(
      config: config,
      apiKey: apiKey,
      prompt: prompt,
      tools: tools,
      attachments: attachments,
      history: history,
      systemPrompt: systemPrompt,
      useStream: false,
      outTraces: traces,
    )) {
      if (event.type == AgentStreamEvent.typeDone && event.text != null) {
        finalReply = event.text!;
      } else if (event.type == AgentStreamEvent.typeError &&
          event.error != null) {
        streamError = event.error;
      }
    }

    if (streamError != null) {
      throw Exception(streamError);
    }
    return (reply: finalReply, traces: traces);
  }

  /// 执行多轮 Tool Calling 流式循环，实时产出思考、工具调用与文本增量事件
  Stream<AgentStreamEvent> executeStream({
    required AgentConfig config,
    required String apiKey,
    required String prompt,
    required List<AgentToolDefinition> tools,
    List<AgentAttachment> attachments = const [],
    List<Map<String, dynamic>> history = const [],
    String? systemPrompt,
    bool useStream = true,
    List<AgentToolTrace>? outTraces,
  }) {
    final controller = StreamController<AgentStreamEvent>();

    () async {
      final traces = outTraces ?? <AgentToolTrace>[];
      var finalReply = '';
      final textBuffer = StringBuffer();

      try {
        final normalizedBaseUrl = config.baseUrl.trim().replaceAll(
              RegExp(r'/+$'),
              '',
            );
        final client = OpenAIClient(
          apiKey: apiKey.trim(),
          baseUrl: normalizedBaseUrl,
          client: dio,
          maxRetries: 1,
        );

        final coreTools = tools.map((def) {
          return Tool(
            name: def.name,
            description: def.description,
            parameters: def.parametersSchema,
            parameterMode: ToolParameterMode.object,
            executable: (Map<String, dynamic> args) async {
              if (!controller.isClosed) {
                controller.add(
                  AgentStreamEvent.toolStart(toolName: def.name, toolArgs: args),
                );
              }
              final sw = Stopwatch()..start();
              try {
                final result = await def.execute(args);
                sw.stop();
                final encoded = jsonEncode(result);
                final summary = _summarize(encoded);
                final ok = result['ok'] != false;
                traces.add(
                  AgentToolTrace(
                    tool: def.name,
                    arguments: args,
                    ok: ok,
                    outputSummary: summary,
                    durationMs: sw.elapsedMilliseconds,
                  ),
                );
                if (!controller.isClosed) {
                  controller.add(
                    AgentStreamEvent.toolEnd(
                      toolName: def.name,
                      toolArgs: args,
                      toolOk: ok,
                      toolOutput: summary,
                      durationMs: sw.elapsedMilliseconds,
                    ),
                  );
                }
                return encoded;
              } catch (e) {
                sw.stop();
                final errJson = jsonEncode({'ok': false, 'error': '$e'});
                final summary = _summarize(errJson);
                traces.add(
                  AgentToolTrace(
                    tool: def.name,
                    arguments: args,
                    ok: false,
                    outputSummary: summary,
                    durationMs: sw.elapsedMilliseconds,
                  ),
                );
                if (!controller.isClosed) {
                  controller.add(
                    AgentStreamEvent.toolEnd(
                      toolName: def.name,
                      toolArgs: args,
                      toolOk: false,
                      toolOutput: summary,
                      durationMs: sw.elapsedMilliseconds,
                    ),
                  );
                }
                return errJson;
              }
            },
          );
        }).toList();

        final state = AgentState(
          sessionId: 'agent_${DateTime.now().microsecondsSinceEpoch}',
        );
        final agent = StatefulAgent(
          name: 'hfut_classroom_agent',
          systemPrompts: [systemPrompt ?? defaultSystemPrompt],
          client: client,
          modelConfig: ModelConfig(model: config.model),
          state: state,
          tools: coreTools,
          withGeneralPrinciples: false,
          disableSubAgents: true,
          maxTurns: config.maxSteps,
        );

        final messages = <LLMMessage>[
          ..._convertHistory(history, config.model),
          _buildUserMessage(prompt, attachments),
        ];

        await for (final event in agent.runStream(
          messages,
          useStream: useStream,
          maxTurns: config.maxSteps,
        )) {
          if (controller.isClosed) break;
          switch (event.eventType) {
            case StreamingEventType.beforeCallModel:
              controller.add(const AgentStreamEvent.status('正在请求模型...'));
            case StreamingEventType.modelRetrying:
              controller.add(const AgentStreamEvent.status('模型响应重试中...'));
            case StreamingEventType.modelChunkMessage:
              final chunk = event.data;
              if (chunk is ModelMessage) {
                final thought = chunk.thought;
                if (thought != null && thought.isNotEmpty) {
                  controller.add(AgentStreamEvent.thinking(thought));
                }
                final delta = chunk.textOutput;
                if (delta != null && delta.isNotEmpty) {
                  textBuffer.write(delta);
                  controller.add(AgentStreamEvent.textDelta(delta));
                }
              }
            case StreamingEventType.fullModelMessage:
              final full = event.data;
              if (full is ModelMessage) {
                final text = (full.textOutput ?? '').trim();
                if (text.isNotEmpty) {
                  finalReply = text;
                }
              }
            case StreamingEventType.functionCallRequest:
            case StreamingEventType.functionCallResult:
              break;
          }
        }

        if (finalReply.isEmpty && textBuffer.isNotEmpty) {
          finalReply = textBuffer.toString().trim();
        }
        if (!controller.isClosed) {
          controller.add(AgentStreamEvent.done(text: finalReply));
        }
      } catch (e) {
        if (!controller.isClosed) {
          controller.add(AgentStreamEvent.error('$e'));
        }
      } finally {
        await controller.close();
      }
    }();

    return controller.stream;
  }

  UserMessage _buildUserMessage(
    String prompt,
    List<AgentAttachment> attachments,
  ) {
    final textBuf = StringBuffer(prompt);
    final imageParts = <ImagePart>[];

    for (final att in attachments) {
      if (att.kind == AgentAttachment.kindImage &&
          att.base64Data != null &&
          att.base64Data!.isNotEmpty) {
        imageParts.add(ImagePart(att.base64Data!, att.mimeType));
      } else if (att.kind == AgentAttachment.kindText &&
          att.textContent != null &&
          att.textContent!.isNotEmpty) {
        textBuf.writeln('\n\n[文本附件: ${att.name} (${att.mimeType})]');
        textBuf.writeln(att.textContent);
      } else if (att.localPath != null && att.localPath!.isNotEmpty) {
        textBuf.writeln(
          '\n\n[附件: ${att.name}, 类型: ${att.kind}, localPath: ${att.localPath}]',
        );
      }
    }

    final parts = <UserContentPart>[
      TextPart(textBuf.toString()),
      ...imageParts,
    ];
    return UserMessage(parts);
  }

  List<LLMMessage> _convertHistory(
    List<Map<String, dynamic>> history,
    String model,
  ) {
    final result = <LLMMessage>[];
    for (final item in history) {
      final role = (item['role'] ?? '').toString().trim().toLowerCase();
      final content = (item['content'] ?? '').toString();
      if (content.isEmpty) continue;
      if (role == 'assistant') {
        result.add(ModelMessage(textOutput: content, model: model));
      } else if (role == 'user') {
        result.add(UserMessage.text(content));
      }
    }
    return result;
  }

  String _summarize(String text, {int maxLen = 400}) {
    final trimmed = text.trim();
    if (trimmed.length <= maxLen) return trimmed;
    return '${trimmed.substring(0, maxLen)}...';
  }
}
