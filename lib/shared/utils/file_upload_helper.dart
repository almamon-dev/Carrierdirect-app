import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/config/app_config.dart';
import '../../app/theme/app_colors.dart';
import 'app_toast.dart';

class UploadedFileInfo {
  final String name;
  final String? path;
  final Uint8List? bytes;
  final int? sizeBytes;
  final bool isImage;

  const UploadedFileInfo({
    required this.name,
    this.path,
    this.bytes,
    this.sizeBytes,
    this.isImage = true,
  });
}

enum UploadSource { camera, gallery, pdfFile }

class FileUploadHelper {
  static const Color primaryColor = AppColors.primary;
  static const Color inputBg = AppColors.surface;
  static const Color inputBorder = AppColors.border;
  static const Color textMain = AppColors.textPrimary;
  static const Color textMuted = AppColors.textSecondary;

  static const int maxUploadBytes = 10 * 1024 * 1024;

  static Future<UploadedFileInfo?> pickFileOrPhoto(
    BuildContext context, {
    String title = 'Upload Document / Photo',
  }) async {
    final UploadSource? selectedSource =
        await showModalBottomSheet<UploadSource?>(
          context: context,
          backgroundColor: Colors.transparent,
          isScrollControlled: true,
          builder: (ctx) {
            return Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 20,
                    offset: Offset(0, -3),
                  ),
                ],
              ),
              child: SafeArea(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 12),
                      Container(
                        width: 44,
                        height: 4.5,
                        decoration: BoxDecoration(
                          color: const Color(0xFFCED0D4),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20.0),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            title,
                            style: const TextStyle(
                              color: textMain,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),

                      // Option 1: Camera
                      _buildSourceOption(
                        icon: Icons.camera_alt_rounded,
                        iconColor: const Color(0xFF0284C7),
                        title: 'Take Photo with Camera',
                        subtitle: 'Capture clear picture using device camera',
                        onTap: () => Navigator.pop(ctx, UploadSource.camera),
                      ),
                      const Divider(color: inputBorder, height: 1, indent: 64),

                      // Option 2: Gallery
                      _buildSourceOption(
                        icon: Icons.photo_library_rounded,
                        iconColor: const Color(0xFF059669),
                        title: 'Choose from Photo Gallery',
                        subtitle: 'Select existing photo from gallery',
                        onTap: () => Navigator.pop(ctx, UploadSource.gallery),
                      ),
                      const Divider(color: inputBorder, height: 1, indent: 64),

                      // Option 3: PDF / Files
                      _buildSourceOption(
                        icon: Icons.description_rounded,
                        iconColor: primaryColor,
                        title: 'Browse PDF & Document Files',
                        subtitle: 'Upload PDF compliance certificate or scan',
                        onTap: () => Navigator.pop(ctx, UploadSource.pdfFile),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            );
          },
        );

    if (selectedSource == null) return null;

    try {
      if (selectedSource == UploadSource.camera) {
        final picker = ImagePicker();
        final photo = await picker.pickImage(
          source: ImageSource.camera,
          maxWidth: 1600,
          maxHeight: 1600,
          imageQuality: 80,
        );
        if (photo != null) {
          final bytes = await photo.readAsBytes();
          return UploadedFileInfo(
            name: _ensureExtension(photo.name, photo.path, fallback: 'jpg'),
            path: photo.path,
            bytes: bytes,
            sizeBytes: bytes.length,
            isImage: true,
          );
        }
      } else if (selectedSource == UploadSource.gallery) {
        final picker = ImagePicker();
        final photo = await picker.pickImage(
          source: ImageSource.gallery,
          maxWidth: 1600,
          maxHeight: 1600,
          imageQuality: 80,
        );
        if (photo != null) {
          final bytes = await photo.readAsBytes();
          return UploadedFileInfo(
            name: _ensureExtension(photo.name, photo.path, fallback: 'jpg'),
            path: photo.path,
            bytes: bytes,
            sizeBytes: bytes.length,
            isImage: true,
          );
        }
      } else if (selectedSource == UploadSource.pdfFile) {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['pdf', 'png', 'jpg', 'jpeg'],
          withData: true,
        );
        if (result != null && result.files.isNotEmpty) {
          final file = result.files.first;
          if (file.size > maxUploadBytes) {
            if (context.mounted) {
              AppToast.error(
                context,
                'Selected file is too large (max 10 MB). Please choose a smaller PDF or photo.',
              );
            }
            return null;
          }
          if (file.path == null && file.bytes == null) {
            if (context.mounted) {
              AppToast.error(
                context,
                'Could not read the selected file from device storage.',
              );
            }
            return null;
          }
          return UploadedFileInfo(
            name: _ensureExtension(
              file.name,
              file.path,
              fallback: file.extension ?? 'pdf',
            ),
            path: file.path,
            bytes: file.bytes,
            sizeBytes: file.size,
            isImage: file.extension?.toLowerCase() != 'pdf',
          );
        }
      }
    } catch (e) {
      AppConfig.debugLog('Error picking file: $e');
      if (context.mounted) {
        AppToast.error(
          context,
          'Could not select file. Please check camera/storage permissions and try again.',
        );
      }
    }
    return null;
  }

  /// Recovers a photo captured just before Android killed the background
  /// Flutter activity during camera/gallery selection.
  static Future<UploadedFileInfo?> recoverLostImage() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final response = await ImagePicker().retrieveLostData();
      if (response.isEmpty || response.file == null) return null;
      final file = response.file!;
      final bytes = await file.readAsBytes();
      return UploadedFileInfo(
        name: _ensureExtension(file.name, file.path, fallback: 'jpg'),
        path: file.path,
        bytes: bytes,
        sizeBytes: bytes.length,
        isImage: true,
      );
    } catch (e) {
      AppConfig.debugLog('Lost image recovery error: $e');
      return null;
    }
  }

  static String _ensureExtension(
    String name,
    String? path, {
    required String fallback,
  }) {
    final trimmed = name.trim();
    if (trimmed.contains('.')) return trimmed;
    if (path != null && path.contains('.')) {
      final ext = path.split('.').last.trim();
      if (ext.isNotEmpty && ext.length <= 5) {
        return '${trimmed.isEmpty ? 'document' : trimmed}.$ext';
      }
    }
    final cleanFallback = fallback.replaceAll('.', '').trim();
    return '${trimmed.isEmpty ? 'document' : trimmed}.$cleanFallback';
  }

  /// Infers an HTTP MIME [MediaType] from a filename/path so multipart backends
  /// validate uploads accurately instead of receiving `application/octet-stream`.
  static MediaType? inferMediaType(String filename, [String? path]) {
    final candidate = filename.contains('.') ? filename : (path ?? '');
    if (!candidate.contains('.')) return null;
    switch (candidate.split('.').last.toLowerCase()) {
      case 'jpg':
      case 'jpeg':
        return MediaType('image', 'jpeg');
      case 'png':
        return MediaType('image', 'png');
      case 'webp':
        return MediaType('image', 'webp');
      case 'heic':
        return MediaType('image', 'heic');
      case 'heif':
        return MediaType('image', 'heif');
      case 'pdf':
        return MediaType('application', 'pdf');
      default:
        return null;
    }
  }

  /// Converts an [UploadedFileInfo] to an [http.MultipartFile] using disk
  /// path when accessible or in-memory [bytes] fallback for Android SAF URIs.
  static Future<http.MultipartFile?> toMultipartFile(
    String field,
    UploadedFileInfo file,
  ) async {
    final contentType = inferMediaType(file.name, file.path);
    final path = file.path;
    if (path != null && path.isNotEmpty && File(path).existsSync()) {
      return http.MultipartFile.fromPath(
        field,
        path,
        filename: file.name,
        contentType: contentType,
      );
    }
    if (file.bytes != null && file.bytes!.isNotEmpty) {
      return http.MultipartFile.fromBytes(
        field,
        file.bytes!,
        filename: file.name,
        contentType: contentType,
      );
    }
    return null;
  }

  static Widget _buildSourceOption({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 12.0),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: textMain,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(color: textMuted, fontSize: 11.5),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.arrow_forward_ios_rounded,
              size: 13,
              color: Color(0xFF8A8D91),
            ),
          ],
        ),
      ),
    );
  }
}
