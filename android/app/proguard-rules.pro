# Rhino contains optional JavaBeans introspection support that is not available on Android.
# The Android runtime does not provide java.beans; suppress these optional desktop-only references.
-dontwarn java.beans.**
