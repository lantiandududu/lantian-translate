import CoreGraphics
import Foundation

public enum GeometryHelpers {
    /// Normalizes a drag start and end point into a non-negative CGRect.
    public static func normalizedRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    /// Converts a selection rect in an AppKit view's bounds (bottom-left origin)
    /// into pixel crop coordinates for a top-left-origin CGImage covering that exact screen.
    public static func imageCropRect(
        selectionInView: CGRect,
        viewBounds: CGRect,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGRect? {
        guard viewBounds.width > 0, viewBounds.height > 0, imageWidth > 0, imageHeight > 0 else {
            return nil
        }

        let clamped = selectionInView.intersection(viewBounds)
        guard !clamped.isNull, clamped.width >= 2, clamped.height >= 2 else {
            return nil
        }

        let scaleX = CGFloat(imageWidth) / viewBounds.width
        let scaleY = CGFloat(imageHeight) / viewBounds.height

        let minX = max(0, floor((clamped.minX - viewBounds.minX) * scaleX))
        let maxX = min(CGFloat(imageWidth), ceil((clamped.maxX - viewBounds.minX) * scaleX))

        // Flip Y from AppKit bottom-left to CGImage top-left.
        let topFromTop = (viewBounds.maxY - clamped.maxY) * scaleY
        let bottomFromTop = (viewBounds.maxY - clamped.minY) * scaleY
        let minY = max(0, floor(topFromTop))
        let maxY = min(CGFloat(imageHeight), ceil(bottomFromTop))

        let width = maxX - minX
        let height = maxY - minY
        guard width >= 2, height >= 2 else {
            return nil
        }

        return CGRect(x: minX, y: minY, width: width, height: height)
    }

    /// Computes a non-clipping toolbar frame in view coordinates (bottom-left origin)
    /// positioned preferentially below the selection, then above, then inside bottom-right.
    public static func toolbarFrame(
        for selection: CGRect,
        toolbarSize: CGSize,
        in containerBounds: CGRect,
        margin: CGFloat = 10
    ) -> CGRect {
        let clampedX = min(
            max(selection.maxX - toolbarSize.width, containerBounds.minX + margin),
            containerBounds.maxX - toolbarSize.width - margin
        )

        // Prefer below selection (lower Y in AppKit coordinates).
        let belowY = selection.minY - margin - toolbarSize.height
        if belowY >= containerBounds.minY + margin {
            return CGRect(x: clampedX, y: belowY, width: toolbarSize.width, height: toolbarSize.height)
        }

        // Otherwise place above selection.
        let aboveY = selection.maxY + margin
        if aboveY + toolbarSize.height <= containerBounds.maxY - margin {
            return CGRect(x: clampedX, y: aboveY, width: toolbarSize.width, height: toolbarSize.height)
        }

        // Full-height selection fallback: inside bottom-right of selection.
        let insideY = max(
            containerBounds.minY + margin,
            min(selection.minY + margin, containerBounds.maxY - toolbarSize.height - margin)
        )
        return CGRect(x: clampedX, y: insideY, width: toolbarSize.width, height: toolbarSize.height)
    }

    /// Computes an ideal floating result window frame near the selected screen area,
    /// staying strictly inside the screen's visible frame (AppKit global bottom-left coordinates).
    public static func resultWindowFrame(
        anchorScreenRect: CGRect,
        windowSize: CGSize,
        visibleFrame: CGRect,
        margin: CGFloat = 12
    ) -> CGRect {
        let clampedWidth = min(windowSize.width, max(280, visibleFrame.width - margin * 2))
        let clampedHeight = min(windowSize.height, max(180, visibleFrame.height - margin * 2))

        func clampX(_ proposedX: CGFloat) -> CGFloat {
            min(max(proposedX, visibleFrame.minX + margin), visibleFrame.maxX - clampedWidth - margin)
        }

        func clampY(_ proposedY: CGFloat) -> CGFloat {
            min(max(proposedY, visibleFrame.minY + margin), visibleFrame.maxY - clampedHeight - margin)
        }

        // 1. Prefer directly below the selection, horizontally aligned with its left edge.
        let belowY = anchorScreenRect.minY - margin - clampedHeight
        if belowY >= visibleFrame.minY + margin {
            return CGRect(x: clampX(anchorScreenRect.minX), y: belowY, width: clampedWidth, height: clampedHeight)
        }

        // 2. Otherwise directly above the selection.
        let aboveY = anchorScreenRect.maxY + margin
        if aboveY + clampedHeight <= visibleFrame.maxY - margin {
            return CGRect(x: clampX(anchorScreenRect.minX), y: aboveY, width: clampedWidth, height: clampedHeight)
        }

        // 3. Otherwise to the right of the selection.
        let rightX = anchorScreenRect.maxX + margin
        if rightX + clampedWidth <= visibleFrame.maxX - margin {
            let alignedTopY = clampY(anchorScreenRect.maxY - clampedHeight)
            return CGRect(x: rightX, y: alignedTopY, width: clampedWidth, height: clampedHeight)
        }

        // 4. Otherwise to the left of the selection.
        let leftX = anchorScreenRect.minX - margin - clampedWidth
        if leftX >= visibleFrame.minX + margin {
            let alignedTopY = clampY(anchorScreenRect.maxY - clampedHeight)
            return CGRect(x: leftX, y: alignedTopY, width: clampedWidth, height: clampedHeight)
        }

        // 5. Fallback: centered in visible screen area.
        let centerX = visibleFrame.midX - clampedWidth * 0.5
        let centerY = visibleFrame.midY - clampedHeight * 0.5
        return CGRect(x: clampX(centerX), y: clampY(centerY), width: clampedWidth, height: clampedHeight)
    }

    /// Expands or collapses a floating window vertically (keeping the top edge anchored when possible)
    /// while staying strictly within the screen's visible frame.
    public static func resizedWindowFrame(
        currentFrame: CGRect,
        heightDelta: CGFloat,
        minHeight: CGFloat,
        maxHeight: CGFloat,
        visibleFrame: CGRect,
        margin: CGFloat = 10
    ) -> CGRect {
        let allowedMax = min(maxHeight, max(minHeight, visibleFrame.height - margin * 2))
        let newHeight = min(max(currentFrame.height + heightDelta, minHeight), allowedMax)
        let actualDelta = newHeight - currentFrame.height

        // Anchor the top edge: grow/shrink downward first.
        var newOriginY = currentFrame.origin.y - actualDelta

        // Clamp vertically inside visibleFrame.
        if newOriginY < visibleFrame.minY + margin {
            newOriginY = visibleFrame.minY + margin
        }
        if newOriginY + newHeight > visibleFrame.maxY - margin {
            newOriginY = visibleFrame.maxY - margin - newHeight
        }

        return CGRect(
            x: currentFrame.origin.x,
            y: newOriginY,
            width: currentFrame.width,
            height: newHeight
        )
    }
}
