import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_baidu_mapapi_base/flutter_baidu_mapapi_base.dart';
import 'package:flutter_baidu_mapapi_map/flutter_baidu_mapapi_map.dart';
import 'package:flutter_baidu_mapapi_search/flutter_baidu_mapapi_search.dart';
import 'package:flutter_bmflocation/flutter_bmflocation.dart';
import 'package:permission_handler/permission_handler.dart';

import '../utils/logger.dart';

class BaiduMapWidget extends StatefulWidget {
  final Function(BMFCoordinate)? onLocationSelected;
  final Function(BMFCoordinate, String)? onLocationSelectedWithAddress;
  final bool showLocationButton;
  final bool showCurrentLocationInfo;

  const BaiduMapWidget({
    super.key,
    this.onLocationSelected,
    this.onLocationSelectedWithAddress,
    this.showLocationButton = true,
    this.showCurrentLocationInfo = true,
  });

  @override
  State<BaiduMapWidget> createState() => _BaiduMapWidgetState();
}

class _BaiduMapWidgetState extends State<BaiduMapWidget> {
  static bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  // 桌面端表单控制器
  final _formKey = GlobalKey<FormState>();
  final _latController = TextEditingController();
  final _lngController = TextEditingController();
  final _addressController = TextEditingController();
  String? _desktopSummary;

  // 移动端地图与定位控制器
  BMFMapController? _mapController;
  BMFCoordinate? _currentPosition;
  BMFCoordinate? _markerPosition;
  String _locationInfo = '正在获取位置...';
  bool _isLoading = true;
  bool _isDisposed = false;
  bool _isLocating = false;

  /// 是否已经移动过地图
  bool _hasMovedToLocation = false;

  /// 是否为用户主动触发
  bool _isManualRelocate = false;

  /// 本次定位请求是否已收到首次回调结果
  bool _hasReceivedFirstFix = false;

  LocationFlutterPlugin? _locationPlugin;

  @override
  void initState() {
    super.initState();
    if (_isMobile) {
      _locationPlugin = LocationFlutterPlugin();
      BMFMapSDK.setAgreePrivacy(true);
      _initLocation();
    } else {
      _isLoading = false;
    }
  }

  /// 初始化定位
  Future<void> _initLocation() async {
    final hasPermission = await _checkPermissions();
    if (_isDisposed) return;

    if (!hasPermission) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    await _initBaiduLocation();
    if (_isDisposed) return;

    await _getCurrentLocation(manual: false);
    if (_isDisposed) return;

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _initBaiduLocation() async {
    final plugin = _locationPlugin;
    if (plugin == null) return;

    plugin.singleLocationCallback(callback: (BaiduLocation result) {
      if (_isDisposed) return;

      // locType 仅 Android 端返回，iOS 恒为 null
      // iOS 用经纬度判定
      if (result.latitude != null &&
          result.longitude != null &&
          (result.locType == null || result.locType! > 0)) {
        final coord = BMFCoordinate(result.latitude!, result.longitude!);
        _handleLocationUpdate(coord, result);
      } else {
        if (mounted) {
          setState(() {
            _locationInfo =
                '定位失败(code=${result.errorCode}, info=${result.errorInfo})，请重试';
            _isLocating = false;
            _isManualRelocate = false;
          });
        }
      }
    });

    await _prepareHighAccuracyLocation();
  }

  /// 配置定位参数
  Future<void> _prepareHighAccuracyLocation() async {
    final plugin = _locationPlugin;
    if (plugin == null) return;

    try {
      final androidOptions = BaiduLocationAndroidOption(
        coordType: BMFLocationCoordType.bd09ll,
        isNeedAddress: true,
        isNeedAltitude: false,
        isNeedLocationPoiList: false,
        isNeedNewVersionRgc: true,
        isNeedLocationDescribe: false,
        openGps: true,
        locationPurpose: BMFLocationPurpose.signIn,
      );

      final iosOptions = BaiduLocationIOSOption(
        coordType: BMFLocationCoordType.bd09ll,
        locationTimeout: 15,
        reGeocodeTimeout: 15,
        desiredAccuracy: BMFDesiredAccuracy.best,
        distanceFilter: 3.0,
      );

      await plugin.prepareLoc(
        androidOptions.getMap(),
        iosOptions.getMap(),
      );
    } catch (e) {
      logger.e('配置定位参数失败：$e');
    }
  }

  /// 处理定位结果
  void _handleLocationUpdate(
    BMFCoordinate coordinate,
    BaiduLocation location,
  ) {
    if (_isDisposed || !mounted) return;

    // 忽略重复定位回调
    if (_hasReceivedFirstFix) {
      return;
    }
    _hasReceivedFirstFix = true;

    setState(() {
      _currentPosition = coordinate;
      _isLocating = false;
      _locationInfo =
          '地址：${location.address ?? ''}\n纬度：${coordinate.latitude.toStringAsFixed(6)}, 经度：${coordinate.longitude.toStringAsFixed(6)}';
    });

    if (_mapController != null) {
      _updateMarkerToPosition(coordinate, triggerCallback: true).then((_) {
        if (_isDisposed || !mounted) return;

        // 只在首次定位 或 用户主动重新定位时移动地图
        if (!_hasMovedToLocation || _isManualRelocate) {
          _moveToMarkerPosition();
          _hasMovedToLocation = true;
          _isManualRelocate = false;
        }
      });
    }
  }

  /// 发起定位
  Future<void> _getCurrentLocation({bool manual = true}) async {
    final plugin = _locationPlugin;
    if (_isDisposed || _isLocating || plugin == null) return;

    setState(() {
      _isLocating = true;
      _hasReceivedFirstFix = false;
      _isManualRelocate = manual;
      _locationInfo = '正在定位...';
    });

    try {
      await plugin.stopLocation();
      if (_isDisposed) return;

      await plugin.singleLocation({
        'isReGeocode': true,
        'isNetworkState': true,
      });

      Future.delayed(const Duration(seconds: 15), () {
        if (_isDisposed || !mounted) return;
        if (_isLocating) {
          setState(() {
            _isLocating = false;
            _isManualRelocate = false;
            _locationInfo = '定位超时，请重试';
          });
        }
      });
    } catch (e) {
      logger.e('定位失败：$e');
      if (!_isDisposed && mounted) {
        setState(() {
          _locationInfo = '定位失败：$e';
          _isLocating = false;
          _isManualRelocate = false;
        });
      }
    }
  }

  /// 权限检查
  Future<bool> _checkPermissions() async {
    var status = await Permission.location.status;

    if (status.isDenied) {
      await Permission.location.request();
      status = await Permission.location.status;
    }

    if (_isDisposed) return false;

    if (status.isPermanentlyDenied) {
      if (mounted) setState(() => _locationInfo = '定位权限被永久拒绝，请前往设置手动开启');
      return false;
    }

    return status.isGranted || PermissionStatus.limited == status;
  }

  Future<String> _updateMarkerToPosition(
    BMFCoordinate position, {
    bool triggerCallback = false,
  }) async {
    if (_isDisposed || _mapController == null) return '';

    await _mapController!.cleanAllMarkers();
    if (_isDisposed || _mapController == null) return '';

    final BMFMarker marker = BMFMarker.icon(
      position: position,
      icon: 'assets/course_helper/location_on_120dp.png',
      title: '当前位置',
      enabled: false,
    );
    await _mapController!.addMarker(marker);
    if (_isDisposed || _mapController == null) return '';

    final String address = await _getAddressFromCoordinate(position);
    if (_isDisposed || !mounted) return address;

    setState(() {
      _markerPosition = position;
      _locationInfo =
          '地址：$address\n纬度：${position.latitude.toStringAsFixed(6)}, 经度：${position.longitude.toStringAsFixed(6)}';
    });

    if (triggerCallback) {
      _triggerCallback(position, address);
    }

    return address;
  }

  void _triggerCallback(BMFCoordinate coordinate, String address) {
    if (widget.onLocationSelectedWithAddress != null) {
      widget.onLocationSelectedWithAddress!(coordinate, address);
    } else if (widget.onLocationSelected != null) {
      widget.onLocationSelected!(coordinate);
    }
  }

  void _moveToMarkerPosition() {
    if (_isDisposed || _mapController == null || _markerPosition == null) return;
    _mapController!
        .setCenterCoordinate(_markerPosition!, true, animateDurationMs: 1000);
    _mapController!.setZoomTo(20.0, animateDurationMs: 1000);
  }

  Future<String> _getAddressFromCoordinate(BMFCoordinate coordinate) async {
    if (_isDisposed) return '未知位置';
    try {
      final option = BMFReverseGeoCodeSearchOption(location: coordinate);
      final search = BMFReverseGeoCodeSearch();
      final completer = Completer<String>();

      search.onGetReverseGeoCodeSearchResult(
        callback: (
          BMFReverseGeoCodeSearchResult? result,
          BMFSearchErrorCode errorCode,
        ) {
          if (completer.isCompleted) return;
          String address = '';
          if (result != null) {
            address = result.address ?? '';
            if (address.isEmpty &&
                result.poiList != null &&
                result.poiList!.isNotEmpty) {
              address = result.poiList!.first.name ?? '';
            }
          }
          completer.complete(address.isNotEmpty ? address : '未知位置');
        },
      );

      await search.reverseGeoCodeSearch(option);

      return await completer.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => '未知位置',
      );
    } catch (e) {
      return '未知位置';
    }
  }

  void _onMapTap(BMFCoordinate coordinate) async {
    if (_isDisposed || _mapController == null) return;

    await _updateMarkerToPosition(coordinate, triggerCallback: true);
    if (_isDisposed || _mapController == null) return;

    _mapController!.setCenterCoordinate(
      coordinate,
      true,
      animateDurationMs: 500,
    );
    _mapController!.setZoomTo(20.0, animateDurationMs: 500);
  }

  void _submitDesktopLocation() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final lat = double.parse(_latController.text.trim());
    final lng = double.parse(_lngController.text.trim());
    final address = _addressController.text.trim().isEmpty
        ? '自定义位置'
        : _addressController.text.trim();
    final coord = BMFCoordinate(lat, lng);
    _triggerCallback(coord, address);
    setState(() {
      _desktopSummary =
          '已应用：$address（纬度 ${lat.toStringAsFixed(6)}, 经度 ${lng.toStringAsFixed(6)}）';
    });
  }

  Widget _buildDesktopFallback(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.location_on_outlined, color: scheme.primary),
                        const SizedBox(width: 8),
                        Text(
                          '手动设置位置坐标（桌面端）',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '桌面端暂不支持百度地图原生控件，请手动输入 BD09 经纬度与地址名称。',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _addressController,
                      decoration: const InputDecoration(
                        labelText: '地址名称',
                        hintText: '例如：合肥工业大学翡翠湖校区 1 教',
                        prefixIcon: Icon(Icons.place_outlined),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => _trySyncDesktopLocation(),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _latController,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                              signed: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: '纬度 (Latitude)',
                              hintText: '31.771234',
                              prefixIcon: Icon(Icons.north),
                              border: OutlineInputBorder(),
                            ),
                            validator: (v) {
                              final val = double.tryParse((v ?? '').trim());
                              if (val == null || val < -90 || val > 90) {
                                return '请输入有效纬度 (-90 ~ 90)';
                              }
                              return null;
                            },
                            onChanged: (_) => _trySyncDesktopLocation(),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            controller: _lngController,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                              signed: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: '经度 (Longitude)',
                              hintText: '117.201234',
                              prefixIcon: Icon(Icons.east),
                              border: OutlineInputBorder(),
                            ),
                            validator: (v) {
                              final val = double.tryParse((v ?? '').trim());
                              if (val == null || val < -180 || val > 180) {
                                return '请输入有效经度 (-180 ~ 180)';
                              }
                              return null;
                            },
                            onChanged: (_) => _trySyncDesktopLocation(),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _submitDesktopLocation,
                      icon: const Icon(Icons.check),
                      label: const Text('应用坐标'),
                    ),
                    if (_desktopSummary != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _desktopSummary!,
                        style: TextStyle(color: scheme.primary, fontSize: 13),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 桌面端输入有效时自动同步回调，方便外层「确认选择」按钮直接读取
  void _trySyncDesktopLocation() {
    final lat = double.tryParse(_latController.text.trim());
    final lng = double.tryParse(_lngController.text.trim());
    if (lat == null || lng == null) return;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return;
    final address = _addressController.text.trim().isEmpty
        ? '自定义位置'
        : _addressController.text.trim();
    _triggerCallback(BMFCoordinate(lat, lng), address);
  }

  @override
  Widget build(BuildContext context) {
    if (!_isMobile) {
      return _buildDesktopFallback(context);
    }

    return Column(
      children: [
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : BMFMapWidget(
                  onBMFMapCreated: (controller) {
                    if (_isDisposed) return;
                    _mapController = controller;

                    if (_currentPosition != null) {
                      _updateMarkerToPosition(
                        _currentPosition!,
                        triggerCallback: true,
                      ).then((_) {
                        if (_isDisposed || !mounted) return;
                        if (!_hasMovedToLocation) {
                          _moveToMarkerPosition();
                          _hasMovedToLocation = true;
                        }
                      });
                    }

                    _mapController!.setMapOnClickedMapBlankCallback(
                      callback: (coordinate) => _onMapTap(coordinate),
                    );
                  },
                  mapOptions: BMFMapOptions(
                    center: _currentPosition ?? BMFCoordinate(0.0, 0.0),
                    zoomLevel: 20,
                    mapType: BMFMapType.Standard,
                  ),
                ),
        ),
        if (widget.showCurrentLocationInfo)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              boxShadow: [
                BoxShadow(
                  color: Theme.of(context).shadowColor.withValues(alpha: 0.5),
                  spreadRadius: 1,
                  blurRadius: 3,
                  offset: const Offset(0, -1),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('位置信息', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(
                  _locationInfo,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    ElevatedButton.icon(
                      onPressed: _isLocating
                          ? null
                          : () => _getCurrentLocation(manual: true),
                      icon: _isLocating
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.my_location, size: 18),
                      label: Text(_isLocating ? '定位中...' : '重新定位'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.primary,
                        foregroundColor: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 12),
                    if (widget.showLocationButton)
                      ElevatedButton.icon(
                        onPressed: _moveToMarkerPosition,
                        icon: const Icon(Icons.center_focus_strong, size: 18),
                        label: const Text('回到中心'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              Theme.of(context).colorScheme.secondary,
                          foregroundColor: Colors.white,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  void dispose() {
    _isDisposed = true;
    _latController.dispose();
    _lngController.dispose();
    _addressController.dispose();
    _locationPlugin?.stopLocation();
    _mapController = null;
    super.dispose();
  }
}
