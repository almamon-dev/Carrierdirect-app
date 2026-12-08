import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../../core/constants/app_constants.dart';
import '../../../../core/routes/app_routes.dart';
import '../../../../core/storage/local_storage.dart';
import '../../../../services/location_service.dart';

/// Data model representing a single onboarding slide.
class OnboardingSlide {
  final String imagePath;
  final String title;
  final String description;

  const OnboardingSlide({
    required this.imagePath,
    required this.title,
    required this.description,
  });
}

/// Premium Modern Onboarding Experience for CarrierDirect Driver App.
/// Closely matches the enterprise logistics UI/UX standard (Uber Freight / Convoy).
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final PageController _pageController = PageController();
  int _currentIndex = 0;
  Timer? _autoSlideTimer;

  static const List<OnboardingSlide> _slides = [
    OnboardingSlide(
      imagePath: 'assets/images/onboarding_loads.png',
      title: 'Smart Dispatch',
      description:
          'Get instant load notifications and accept jobs with a single tap.',
    ),
    OnboardingSlide(
      imagePath: 'assets/images/onboarding_navigation.png',
      title: 'Live GPS Navigation',
      description:
          'Follow optimized commercial truck routes with real-time waypoint tracking, bridge clearances, and live traffic delay alerts.',
    ),
    OnboardingSlide(
      imagePath: 'assets/images/onboarding_connected.png',
      title: 'Instant Digital POD',
      description:
          'Complete deliveries with digital signatures, secure proof of delivery, and faster payment processing.',
    ),
  ];

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    );
  }

  @override
  void dispose() {
    _autoSlideTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _handleComplete() async {
    // Save onboarding completed flag in local storage
    try {
      await LocalStorage().setBool(AppConstants.keyOnboardingCompleted, true);
    } catch (_) {}

    if (!mounted) return;

    // Check if location permission is already granted
    final isLocationGranted = await LocationService().checkPermission();
    if (!mounted) return;

    if (!isLocationGranted) {
      // Direct driver seamlessly into the Location Access flow
      Navigator.of(context).pushReplacementNamed(AppRoutes.locationPermission);
    } else {
      // If location is already granted, proceed directly to login
      Navigator.of(context)
          .pushNamedAndRemoveUntil(AppRoutes.login, (route) => false);
    }
  }

  void _onNextPressed() {
    if (_currentIndex < _slides.length - 1) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOutCubic,
      );
    } else {
      _handleComplete();
    }
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final bottomInset =
        mediaQuery.padding.bottom > 0 ? mediaQuery.padding.bottom : 16.0;

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: SizedBox.expand(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 1. Full-Screen Immersive Illustration PageView
            Positioned.fill(
              child: PageView.builder(
                controller: _pageController,
                itemCount: _slides.length,
                onPageChanged: (index) {
                  setState(() => _currentIndex = index);
                },
                itemBuilder: (context, index) {
                  final slide = _slides[index];
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      // Immersive illustration background
                      Image.asset(
                        slide.imagePath,
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        errorBuilder: (_, _, _) => Container(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
                            ),
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.local_shipping_rounded,
                              size: 72,
                              color: Color(0xFF334155),
                            ),
                          ),
                        ),
                      ),

                      // Top dark vignette for logo and status bar readability
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 160,
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.black.withValues(alpha: 0.75),
                                Colors.transparent,
                              ],
                            ),
                          ),
                        ),
                      ),

                      // Bottom soft gradient to blend smoothly into the white bottom sheet
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 120,
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.40),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),

            // 2. Top App Bar: Brand Logo & Subtle "Skip" Button
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      // CarrierDirect Driver Logo
                      _buildBrandLogo(),

                      // Subtle Skip Option (Hidden on the last slide)
                      AnimatedOpacity(
                        opacity: _currentIndex == _slides.length - 1 ? 0.0 : 1.0,
                        duration: const Duration(milliseconds: 200),
                        child: TextButton(
                          onPressed: _currentIndex == _slides.length - 1
                              ? null
                              : _handleComplete,
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white.withValues(alpha: 0.90),
                            backgroundColor: Colors.black.withValues(alpha: 0.35),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.20),
                              ),
                            ),
                          ),
                          child: Text(
                            'Skip',
                            style: GoogleFonts.inter(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // 3. Premium White Bottom Sheet with Rounded Corners & Shadows
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: EdgeInsets.fromLTRB(22, 26, 22, bottomInset + 14),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                  boxShadow: [
                    BoxShadow(
                      color: Color(0x33000000),
                      blurRadius: 28,
                      spreadRadius: 2,
                      offset: Offset(0, -8),
                    ),
                  ],
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Slide Title (Clean Modern Typography in Dark Navy #0F172A)
                      Text(
                        _slides[_currentIndex].title,
                        style: GoogleFonts.inter(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: const Color(0xFF0F172A),
                          letterSpacing: -0.6,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 10),

                      // Slide Description
                      Text(
                        _slides[_currentIndex].description,
                        style: GoogleFonts.inter(
                          fontSize: 14.5,
                          color: const Color(0xFF64748B),
                          height: 1.5,
                          fontWeight: FontWeight.w400,
                          letterSpacing: -0.1,
                        ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 24),

                      // Bottom Controls: Pill Page Indicators & Prominent Orange Action Button
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // 3 Pill-style Page Indicators
                          Row(
                            children: List.generate(_slides.length, (index) {
                              final isActive = index == _currentIndex;
                              return AnimatedContainer(
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeOutCubic,
                                margin: const EdgeInsets.only(right: 6),
                                width: isActive ? 26 : 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: isActive
                                      ? const Color(0xFFFF4A1F)
                                      : const Color(0xFFCBD5E1),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              );
                            }),
                          ),

                          // Prominent Orange Next / Get Started Button
                          GestureDetector(
                            onTap: _onNextPressed,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 250),
                              padding: EdgeInsets.symmetric(
                                horizontal:
                                    _currentIndex == _slides.length - 1 ? 24 : 20,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFF4A1F),
                                borderRadius: BorderRadius.circular(28),
                                boxShadow: [
                                  BoxShadow(
                                    color: const Color(0xFFFF4A1F)
                                        .withValues(alpha: 0.35),
                                    blurRadius: 16,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _currentIndex == _slides.length - 1
                                        ? 'Get Started'
                                        : 'Next',
                                    style: GoogleFonts.inter(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Icon(
                                    _currentIndex == _slides.length - 1
                                        ? Icons.check_circle_rounded
                                        : Icons.arrow_forward_rounded,
                                    size: 16,
                                    color: Colors.white,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Builds the top CarrierDirect Logo badge.
  Widget _buildBrandLogo() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.40),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.15),
          width: 0.8,
        ),
      ),
      child: Image.asset(
        'assets/images/Logo.png',
        height: 24,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.location_on_rounded,
              color: Color(0xFFFF4A1F),
              size: 16,
            ),
            const SizedBox(width: 5),
            Text(
              'CarrierDirect',
              style: GoogleFonts.inter(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
