import 'package:flutter/material.dart';

import '../../../../shared/widgets/section_header.dart';

import 'package:cached_network_image/cached_network_image.dart';

import '../../../../shared/widgets/desktop_scroll_wrapper.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../core/models/tmdb_details.dart';

class MovieProductionCompanies extends StatefulWidget {
  final List<TmdbProductionCompany> productionCompanies;
  final Color? textColor;
  final Color? textSecondary;

  final bool isLoading;

  const MovieProductionCompanies({
    super.key,
    required this.productionCompanies,
    this.isLoading = false,
    this.textColor,
    this.textSecondary,
  });

  @override
  State<MovieProductionCompanies> createState() =>
      _MovieProductionCompaniesState();
}

class _MovieProductionCompaniesState extends State<MovieProductionCompanies> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isLoading && widget.productionCompanies.isEmpty) {
      return const SizedBox.shrink();
    }

    final isDesktop = context.isDesktop;
    final displayCount = widget.isLoading
        ? 4
        : widget.productionCompanies.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isDesktop) ...[
          const SectionHeader(title: 'Production', isLarge: true),
          const SizedBox(height: 16),
          SizedBox(
            height: 50, // Reduced for TV
            child: DesktopScrollWrapper(
              controller: _scrollController,
              child: ListView.separated(
                controller: _scrollController,
                clipBehavior: Clip.none,
                scrollDirection: Axis.horizontal,
                itemCount: displayCount,
                separatorBuilder: (_, _) => const SizedBox(width: 24),
                itemBuilder: (context, index) => widget.isLoading
                    ? _buildShimmerItem(context, isDesktop: true)
                    : _buildDesktopItem(context, index),
              ),
            ),
          ),
          const SizedBox(height: 50),
        ] else ...[
          Text(
            "PRODUCTION",
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 16,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 50,
            child: ListView.builder(
              clipBehavior: Clip.none,
              scrollDirection: Axis.horizontal,
              itemCount: displayCount,
              itemBuilder: (context, index) => widget.isLoading
                  ? _buildShimmerItem(context, isDesktop: false)
                  : _buildMobileItem(context, index),
            ),
          ),
          const SizedBox(height: 32),
        ],
      ],
    );
  }

  Widget _buildDesktopItem(BuildContext context, int index) {
    final c = widget.productionCompanies[index];
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasLogo = c.logoImageUrl != null && c.logoImageUrl!.isNotEmpty;

    return Container(
      padding: const EdgeInsets.all(6),
      // The rail is 50 tall and the logo 20: centre it instead of
      // pinning it to the top edge.
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isDark ? Colors.white : Colors.black.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: hasLogo
          ? CachedNetworkImage(
              imageUrl: c.logoImageUrl!,
              height: 20,
              fit: BoxFit.contain,
              placeholder: (_, _) => const SizedBox(width: 20, height: 20),
              errorWidget: (_, _, _) => _buildTextLogo(c.name, isDark, 8),
            )
          : _buildTextLogo(c.name, isDark, 8),
    );
  }

  Widget _buildMobileItem(BuildContext context, int index) {
    final company = widget.productionCompanies[index];
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasLogo =
        company.logoImageUrl != null && company.logoImageUrl!.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(right: 16),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: isDark ? Colors.white : Colors.black.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: hasLogo
          ? CachedNetworkImage(
              imageUrl: company.logoImageUrl!,
              fit: BoxFit.contain,
              width: 100,
              placeholder: (_, _) => const SizedBox.shrink(),
              errorWidget: (_, _, _) =>
                  _buildTextLogo(company.name, isDark, 10),
            )
          : _buildTextLogo(company.name, isDark, 10),
    );
  }

  Widget _buildTextLogo(String name, bool isDark, double fontSize) {
    return Center(
      child: Text(
        name,
        style: TextStyle(
          color: isDark ? Colors.black : Colors.black87,
          fontSize: fontSize,
          fontWeight: FontWeight.bold,
        ),
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _buildShimmerItem(BuildContext context, {required bool isDesktop}) {
    return Container(
      width: 100,
      // Desktop spacing comes from the list separator (24); the old
      // margin stacked on top of it for a 40 dp shimmer gap.
      margin: isDesktop ? EdgeInsets.zero : const EdgeInsets.only(right: 16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
    );
  }
}
