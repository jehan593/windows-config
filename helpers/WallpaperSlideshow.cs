using System;
using System.IO;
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
        void GetSlideshow(out IShellItemArray items);
        void SetSlideshowOptions(uint flags, uint milliseconds);
        void GetSlideshowOptions(out uint flags, out uint milliseconds);
        void AdvanceSlideshow();
        void GetStatus(out uint state);
    }

    [ComImport, Guid("B63EA76D-1F85-456F-A19C-48159EFA858B"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItemArray
    {
        void BindToHandler();
        void GetPropertyStore();
        void GetPropertyDescriptionList();
        void GetAttributes();
        void GetCount(out uint count);
        void GetItemAt(uint index, out IShellItem item);
    }

    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem
    {
        void BindToHandler();
        void GetParent();
        void GetDisplayName(uint type, [MarshalAs(UnmanagedType.LPWStr)] out string path);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, PreserveSig = false)]
    private static extern void SHParseDisplayName(string path, IntPtr context,
        out IntPtr pidl, uint attributes, IntPtr result);

    [DllImport("shell32.dll", PreserveSig = false)]
    private static extern void SHCreateShellItemArrayFromIDLists(uint count,
        IntPtr[] pidls, out IntPtr items);

    private static IDesktopWallpaper GetDesktop()
    {
        var clsid = new Guid("C2CF3110-460E-4FC1-B9D0-8A1C0C9CC4BD");
        return (IDesktopWallpaper)Activator.CreateInstance(Type.GetTypeFromCLSID(clsid));
    }

    public static bool IsConfigured(string folder, uint interval)
    {
        const uint Enabled = 1, Slideshow = 2, FileSystemPath = 0x80058000;
        var desktop = GetDesktop();
        IShellItemArray items = null;
        IShellItem item = null;
        try
        {
            desktop.GetStatus(out uint state);
            if ((state & (Enabled | Slideshow)) != (Enabled | Slideshow)) return false;
            desktop.GetSlideshowOptions(out uint flags, out uint period);
            if (flags != 0 || period != interval) return false;

            desktop.GetSlideshow(out items);
            if (items == null) return false;
            items.GetCount(out uint count);
            if (count != 1) return false;
            items.GetItemAt(0, out item);
            item.GetDisplayName(FileSystemPath, out string path);
            return string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(folder)),
                Path.TrimEndingDirectorySeparator(path), StringComparison.OrdinalIgnoreCase);
        }
        finally
        {
            if (item != null) Marshal.ReleaseComObject(item);
            if (items != null) Marshal.ReleaseComObject(items);
            Marshal.ReleaseComObject(desktop);
        }
    }

    public static void SetFolder(string folder, uint interval)
    {
        var desktop = GetDesktop();
        IntPtr pidl = IntPtr.Zero, items = IntPtr.Zero;
        try
        {
            SHParseDisplayName(folder, IntPtr.Zero, out pidl, 0, IntPtr.Zero);
            SHCreateShellItemArrayFromIDLists(1, new[] { pidl }, out items);
            desktop.SetSlideshow(items);
            desktop.SetSlideshowOptions(0, interval);
        }
        finally
        {
            if (items != IntPtr.Zero) Marshal.Release(items);
            Marshal.FreeCoTaskMem(pidl);
            Marshal.ReleaseComObject(desktop);
        }

        // Explorer can still report the previous desktop just after SetSlideshow.
        // Poll the readback only. Reapplying the folder restarts the slideshow.
        for (int attempt = 0; attempt <= 20; attempt++)
        {
            if (attempt != 0) System.Threading.Thread.Sleep(250);
            if (IsConfigured(folder, interval)) return;
        }
        throw new InvalidOperationException("Windows did not confirm the slideshow folder, interval and order within 5 seconds.");
    }
}
