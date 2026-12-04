import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../api/image.dart';
import '../../../api/sign_in.dart';
import '../../../models/user.dart';
import '../../../session/account.dart';
import '../../../widgets/sub_page_bar.dart';
import 'sign_in.dart';

class NormalSign implements SignStrategy {
  @override
  Future<void> execute(
    BuildContext context,
    SignInPageState state,
    SignParams params,
  ) async {
    // 不需要额外操作，图片分配在账号选择回调中处理
  }

  @override
  Future<String?> signForAccount(
    User user,
    SignParams params,
    SignInPageState state,
  ) async {
    final api = SignInApi(user);
    final objectId = params.getUserObjectId(user.uid);
    if (state.isGroupSign) {
      return await api.groupSign(
        params.active.id,
        objectId: objectId,
      );
    }

    final userValidate = state.getUserCaptchaValidate(user.uid);
    final validate = userValidate?['validate'];

    return await api.normalSign(
      params.courseId,
      params.active.id,
      objectId: objectId,
      validate: validate,
      url: params.active.url,
    );
  }

  static Widget buildSignArea(SignInPageState state) {
    final needPhoto = state.needPhoto;
    // 检查所有选中的账号是否都有objectId
    final allPhotoTaken = state.selectedAccounts.every((user) {
      final objectId = state.signParams.getUserObjectId(user.uid);
      return objectId != null && objectId.isNotEmpty;
    });
    final canSign =
        state.selectedAccounts.isNotEmpty && (!needPhoto || allPhotoTaken);

    return Builder(
      builder: (BuildContext context) {
        final colorScheme = Theme.of(context).colorScheme;
        return Container(
          decoration: courseHelperCardDecoration(context),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (needPhoto) ...[
                  // 拍照和相册按钮
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ElevatedButton.icon(
                          onPressed: state.selectedAccounts.isEmpty ||
                                  allPhotoTaken
                              ? null
                              : () => _takeBatchPhotoDirect(
                                  state, ImageSource.camera, context),
                          icon: const Icon(Icons.camera_alt),
                          label: const Text('拍照'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colorScheme.primary,
                            foregroundColor: colorScheme.onPrimary,
                          ),
                        ),
                        const SizedBox(width: 32),
                        ElevatedButton.icon(
                          onPressed: state.selectedAccounts.isEmpty ||
                                  allPhotoTaken
                              ? null
                              : () => _takeBatchPhotoDirect(
                                  state, ImageSource.gallery, context),
                          icon: const Icon(Icons.photo_library),
                          label: const Text('相册'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colorScheme.primary,
                            foregroundColor: colorScheme.onPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],

                // 签到按钮
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: canSign
                        ? () {
                            if (needPhoto &&
                                state.signParams.photoCount <
                                    state.selectedAccounts.length) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                      '请为所有账号上传照片（已上传 ${state.signParams.photoCount}/${state.selectedAccounts.length}）'),
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                              return;
                            }
                            state.performMultiSign();
                          }
                        : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colorScheme.primary,
                      foregroundColor: colorScheme.onPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: const Text(
                      '立即签到',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static Future<void> _takeBatchPhotoDirect(
    SignInPageState state,
    ImageSource source,
    BuildContext context,
  ) async {
    final BuildContext stateContext = state.context;
    final selectedAccounts = state.selectedAccounts;

    if (selectedAccounts.isEmpty) return;

    final isMobile = Platform.isAndroid || Platform.isIOS;

    if (isMobile && source == ImageSource.camera) {
      final status = await Permission.camera.request();
      if (status != PermissionStatus.granted) {
        if (stateContext.mounted) {
          ScaffoldMessenger.of(stateContext).showSnackBar(
            const SnackBar(content: Text('需要相机权限才能拍照')),
          );
        }
        return;
      }
    }

    List<XFile> pickedFiles = [];

    // 计算起始索引（从已上传的数量开始）
    final startIndex = state.signParams.photoCount;
    final neededCount = selectedAccounts.length;
    final photoCount = neededCount - startIndex;

    try {
      if (!isMobile) {
        // Windows/Linux 桌面端降级：使用 file_picker 选取本地图片文件
        final picked = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: photoCount > 1,
        );
        if (picked != null) {
          pickedFiles = picked.paths
              .whereType<String>()
              .take(photoCount > 0 ? photoCount : 1)
              .map((p) => XFile(p))
              .toList();
        }
      } else {
        final picker = ImagePicker();
        if (source == ImageSource.gallery) {
          // pickMultiImage 的 limit 不能小于 2
          if (photoCount <= 1) {
            final pickedFile = await picker.pickImage(
              source: ImageSource.gallery,
              maxHeight: 1920,
              maxWidth: 1440,
            );
            if (pickedFile != null) {
              pickedFiles = [pickedFile];
            }
          } else {
            pickedFiles = await picker.pickMultiImage(limit: photoCount);
          }
        } else {
          final pickedFile = await picker.pickImage(
            source: ImageSource.camera,
            maxHeight: 1920,
            maxWidth: 1440,
          );
          if (pickedFile != null) {
            pickedFiles = [pickedFile];
          }
        }
      }
    } catch (e) {
      if (stateContext.mounted) {
        ScaffoldMessenger.of(stateContext).showSnackBar(
          SnackBar(content: Text('选择图片错误：$e')),
        );
      }
      return;
    }

    if (pickedFiles.isEmpty) {
      return;
    }

    final int remainingCount = neededCount - startIndex;
    if (pickedFiles.length > remainingCount) {
      pickedFiles = pickedFiles.sublist(0, remainingCount);
    }

    // 串行上传图片（避免token冲突）
    for (int i = 0; i < pickedFiles.length; i++) {
      final int index = startIndex + i;
      final user = selectedAccounts[index];
      final pickedFile = pickedFiles[i];

      AccountManager.setCurrentSessionTemp(user.uid);

      // 设置图片和上传状态
      state.setUserImage(user.uid, File(pickedFile.path));
      state.setUserUploadingStatus(user.uid, true);

      try {
        final api = CXImageApi(user);
        final objectId = await api.uploadImage(File(pickedFile.path));

        if (objectId != null) {
          state.signParams.setUserObjectId(user.uid, objectId);
          state.setUserUploadingStatus(user.uid, false);
          state.refresh();
        } else {
          state.signParams.setUserObjectId(user.uid, '');
          state.setUserUploadFailed(user.uid);
        }
      } catch (e) {
        state.setUserUploadFailed(user.uid);
      }
    }
    AccountManager.setCurrentSessionTemp(state.currentUser!.uid);
  }
}
