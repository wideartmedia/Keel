// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

namespace Keel
{
    /// Systemowe okno wyboru folderu. WPF w .NET Framework go nie udostępnia, więc program używa interfejsu powłoki.
    internal static class FolderDialog
    {
        private const uint PickFolders = 0x20, FileSystemOnly = 0x40, PathMustExist = 0x800;
        private const uint FileSystemPath = 0x80058000;

        [ComImport, Guid("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7")] private class OpenDialog { }

        [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IShellItem
        {
            void BindToHandler(IntPtr context, ref Guid handler, ref Guid id, out IntPtr result);
            void GetParent(out IShellItem parent);
            void GetDisplayName(uint kind, out IntPtr name);
            void GetAttributes(uint mask, out uint attributes);
            void Compare(IShellItem other, uint hint, out int order);
        }

        [ComImport, Guid("42F85136-DB7E-439C-85F1-E4075D135FC8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IFileDialog
        {
            [PreserveSig] int Show(IntPtr owner);
            void SetFileTypes(uint count, IntPtr types);
            void SetFileTypeIndex(uint index);
            void GetFileTypeIndex(out uint index);
            void Advise(IntPtr events, out uint cookie);
            void Unadvise(uint cookie);
            void SetOptions(uint options);
            void GetOptions(out uint options);
            void SetDefaultFolder(IShellItem folder);
            void SetFolder(IShellItem folder);
            void GetFolder(out IShellItem folder);
            void GetCurrentSelection(out IShellItem item);
            void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string name);
            void GetFileName(out IntPtr name);
            void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string title);
            void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string text);
            void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string text);
            void GetResult(out IShellItem item);
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern int SHCreateItemFromParsingName(string path, IntPtr context, ref Guid id, out IShellItem item);

        /// Ścieżka wybranego folderu albo null po anulowaniu.
        internal static string Choose(Window owner, string title, string button, string start)
        {
            var dialog = (IFileDialog)new OpenDialog();
            try
            {
                uint options;
                dialog.GetOptions(out options);
                dialog.SetOptions(options | PickFolders | FileSystemOnly | PathMustExist);
                dialog.SetTitle(title);
                dialog.SetOkButtonLabel(button);
                IShellItem folder;
                Guid id = typeof(IShellItem).GUID;
                if (start != null && SHCreateItemFromParsingName(start, IntPtr.Zero, ref id, out folder) == 0) dialog.SetFolder(folder);
                if (dialog.Show(owner == null ? IntPtr.Zero : new WindowInteropHelper(owner).Handle) != 0) return null;
                IShellItem result;
                IntPtr name;
                dialog.GetResult(out result);
                result.GetDisplayName(FileSystemPath, out name);
                try { return Marshal.PtrToStringUni(name); } finally { Marshal.FreeCoTaskMem(name); }
            }
            finally { Marshal.ReleaseComObject(dialog); }
        }
    }
}
