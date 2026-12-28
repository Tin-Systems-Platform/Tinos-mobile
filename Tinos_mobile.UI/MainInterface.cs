using Aura.UI;
using Aura.UI.Components;
using Cosmos.Kernel.System.Graphics;
using Cosmos.Kernel.System.Graphics.Fonts;
using System;
using System.Collections.Generic;
using System.Text;

namespace Tinos_mobile.UI
{
    public class MainInterface
    {
        Canvas screen = Canvas.GetFullScreen();

        public void Initialize()
        {
            Gui.Initialize(screen, PCScreenFont.DefaultFont);
        }

        public void main()
        {
            Button button = new Button("Hello", 40, 120, 320, 80);
            button.Click = () => { /* ... */ };
        }
    }
}
