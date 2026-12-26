using System;
using System.Runtime.InteropServices;

public static class WallpaperSlideshow
{
    [ComImport, Guid("B92B56A9-8B55-4E14-9A89-0199BBB6F93B"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDesktopWallpaper
    {
        // Preserve the native COM method order up to the slideshow methods.
        void SetWallpaper();
        void GetWallpaper();
        void GetMonitorDevicePathAt();
        void GetMonitorDevicePathCount();
        void GetMonitorRECT();
        void SetBackgroundColor();
        void GetBackgroundColor();
        void SetPosition();
        void GetPosition();
        void SetSlideshow(IntPtr items);
        void GetSlideshow();
        void SetSlideshowOptions(uint flags, uint milliseconds);
        void GetSlideshowOptions(out uint flags, out uint milliseconds);
        void AdvanceSlideshow();
        void GetStatus(out uint state);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, PreserveSig = false)]
    private static extern void SHParseDisplayName(string path, IntPtr context,
        out IntPtr pidl, uint attributes, IntPtr result);

    [DllImport("shell32.dll", PreserveSig = false)]
    private static extern void SHCreateShellItemArrayFromIDLists(uint count,
        IntPtr[] pidls, out IntPtr items);

    public static void SetFolder(string folder, uint interval)
    {
        var clsid = new Guid("C2CF3110-460E-4FC1-B9D0-8A1C0C9CC4BD");
        var desktop = (IDesktopWallpaper)Activator.CreateInstance(Type.GetTypeFromCLSID(clsid));
        IntPtr pidl = IntPtr.Zero, items = IntPtr.Zero;
        try
        {
            SHParseDisplayName(folder, IntPtr.Zero, out pidl, 0, IntPtr.Zero);
            SHCreateShellItemArrayFromIDLists(1, new[] { pidl }, out items);
            desktop.SetSlideshow(items);
            desktop.SetSlideshowOptions(0, interval);
            desktop.GetSlideshowOptions(out uint flags, out uint period);
            desktop.GetStatus(out uint state);
            const uint SlideshowEnabled = 1;
            if ((state & SlideshowEnabled) == 0 || flags != 0 || period != interval)
                throw new InvalidOperationException("Windows did not confirm the slideshow settings.");
        }
        finally
        {
            if (items != IntPtr.Zero) Marshal.Release(items);
            Marshal.FreeCoTaskMem(pidl);
            Marshal.ReleaseComObject(desktop);
        }
    }
}
