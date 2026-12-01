#ifndef VIC_I18N_H
#define VIC_I18N_H

/* French / English: TR("français", "English"), picked when drawn */
extern volatile int i18n_en;
#define TR(fr, en) (i18n_en ? (en) : (fr))

#endif
